import Foundation
import CoreVideo

/// حالة الاتصال بالجهاز، تعرضها الواجهة.
final class PS5Link: ObservableObject {
    static let shared = PS5Link()

    enum Route: Equatable { case lan, remoteHost, psn }

    enum State: Equatable {
        case idle
        case waking
        case connecting
        case streaming
        case pinRequired(incorrect: Bool)
        case ended(String)
        case failed(String)

        var text: String {
            switch self {
            case .idle: return ""
            case .waking: return "جارٍ إيقاظ الجهاز…"
            case .connecting:
                switch PS5Link.shared.route {
                case .lan: return "جارٍ الاتصال بالجهاز…"
                case .remoteHost: return "جارٍ الاتصال بالجهاز عبر الإنترنت…"
                case .psn: return PS5Link.shared.psnStep.isEmpty ? "جارٍ الاتصال عبر خوادم PlayStation…" : PS5Link.shared.psnStep
                }
            case .streaming: return ""
            case .pinRequired(let wrong): return wrong ? "رمز الدخول غير صحيح، حاول مرة أخرى" : "الجهاز يطلب رمز الدخول"
            case .ended(let why): return "انتهت الجلسة: \(why)"
            case .failed(let why): return "تعذر الاتصال: \(why)"
            }
        }
        var isBusy: Bool { self == .waking || self == .connecting }
    }

    @Published var state: State = .idle
    @Published var consoleName = ""
    @Published var route: Route = .lan
    var remote: Bool { route != .lan }
    @Published var psnStep = ""

    // الدردشة الصوتية
    @Published var micOn = false
    // لوحة مفاتيح الجهاز: nil = مغلقة
    @Published var keyboardText: String?
    // اللعبة الحالية (من استعلام الجهاز)
    @Published var gameName: String?
}

/// مصدر صورة حقيقي: بث مباشر من البلايستيشن عبر الشبكة المحلية، أو عبر الإنترنت
/// (عنوان خارجي مع فتح المنافذ، أو خوادم PlayStation بدون أي إعداد).
final class PS5StreamSource: StreamSource {
    let name: String
    var onFrame: ((CVPixelBuffer) -> Void)?

    private let console: PairedConsole
    private let settings: NovaSettings
    private var session: OpaquePointer?
    private var selfRef: Unmanaged<PS5StreamSource>?
    private var decoder: VideoDecoder?
    private let audio = OpusAudioPlayer()
    private let controller = ControllerBridge()
    private let haptics = HapticsBridge()
    private let mic = MicCapture()
    private var host: String
    private var route: PS5Link.Route = .lan
    private var task: Task<Void, Never>?
    private var gameWatcher: Task<Void, Never>?
    private var stopped = false
    private var psnRetried = false
    /// الإنشاء والبدء والتحرير على طابور واحد: البدء عبر PSN قد يستغرق ثواني، والتحرير ينتظره.
    private let sessionQueue = DispatchQueue(label: "nova.ps5.session", qos: .userInitiated)

    init(console: PairedConsole) {
        self.console = console
        self.settings = AppSettings.shared.current
        self.name = console.nickname.isEmpty ? "PlayStation 5" : console.nickname
        self.host = console.host
    }

    private var remoteHost: String? {
        guard let r = console.remoteHost?.trimmingCharacters(in: .whitespaces), !r.isEmpty else { return nil }
        return r
    }

    private var psnAvailable: Bool { console.canUsePSN && PSNAccount.shared.isSignedIn }

    /// يختار المسار: الشبكة المحلية أولًا، ثم العنوان الخارجي، ثم خوادم PlayStation.
    /// يعيد حالة الجهاز إن أجاب على الاستعلام.
    private func chooseRoute() async -> PS5Discovery.Console? {
        ConnectionLog.add("console \(name): lan=\(console.host) remote=\(remoteHost ?? "-") psnOnly=\(console.psnOnly) psnReady=\(psnAvailable) duid=\(console.duid == nil ? "no" : "yes")")
        ConnectionLog.add("settings: forceInternet=\(settings.remoteForce) autoFallback=\(settings.remoteAutoFallback) psnFallback=\(settings.psnFallback) network=\(SystemMonitor.networkDescription)")
        if console.psnOnly {
            route = .psn; return nil
        }
        if settings.remoteForce {
            if let r = remoteHost {
                route = .remoteHost; host = r
                let c = await PS5Discovery.query(host: r, timeout: 2.5)
                ConnectionLog.add("forced internet: query \(r) -> \(c.map { $0.awake ? "awake" : "rest" } ?? "no reply")")
                return c
            }
            if psnAvailable { ConnectionLog.add("forced internet: no external address, using PSN"); route = .psn; return nil }
        }
        if let local = await PS5Discovery.query(host: console.host, timeout: 1.5) {
            ConnectionLog.add("lan query \(console.host) -> \(local.awake ? "awake" : "rest")")
            route = .lan; host = console.host
            return local
        }
        ConnectionLog.add("lan query \(console.host) -> no reply")
        if settings.remoteAutoFallback {
            if let r = remoteHost {
                route = .remoteHost; host = r
                if let c = await PS5Discovery.query(host: r, timeout: 2.5) {
                    ConnectionLog.add("remote query \(r) -> \(c.awake ? "awake" : "rest")")
                    return c
                }
                ConnectionLog.add("remote query \(r) -> no reply")
                // لا رد من العنوان الخارجي: إن توفر PSN فهو أضمن
                if psnAvailable && settings.psnFallback { route = .psn; return nil }
                return nil
            }
            if psnAvailable && settings.psnFallback { route = .psn; return nil }
        }
        route = .lan; host = console.host
        return nil
    }

    func start() {
        PS5Library.ensureInitialized()
        ConnectionLog.clear()
        psnRetried = false
        let link = PS5Link.shared
        link.consoleName = name
        link.psnStep = ""
        link.micOn = false
        link.keyboardText = nil
        link.gameName = nil
        ZoneStore.shared.sessionStarted()
        task = Task { [weak self] in
            guard let self else { return }
            // 0) اختيار المسار (البيت، عنوان خارجي، أو خوادم PlayStation)
            let status = await self.chooseRoute()
            let route = self.route
            ConnectionLog.add("route: \(route)")
            await MainActor.run { link.route = route }
            if Task.isCancelled || self.stopped { return }

            if route == .psn {
                // خوادم سوني توقظ الجهاز وتفتح الطريق إليه، لا نحتاج إيقاظًا يدويًا
                let psn = PSNAccount.shared
                if psn.needsRelogin {
                    ConnectionLog.add("psn: signed in without a client duid, sign-in again needed")
                    await MainActor.run {
                        link.state = .failed("لازم تسجّل دخول PlayStation من جديد مرة وحدة: الدخول القديم بالتطبيق ما بيسمح فيه سوني للعب عن بعد. من تبويب «الأجهزة» › بطاقة حساب PlayStation، اضغط «تسجيل دخول جديد».")
                    }
                    return
                }
                let wait = psn.cooldownRemaining
                if wait > 0 {
                    ConnectionLog.add("psn: cooldown active, \(wait)s left (Sony asked to wait after a 403)")
                    await MainActor.run {
                        link.state = .failed("سوني طلبت الانتظار قبل المحاولة عبر الإنترنت. جرّب بعد \(max(1, (wait + 59) / 60)) دقيقة؛ المحاولة قبلها بتطوّل الانتظار.")
                    }
                    return
                }
                do {
                    let token = try await PSNAccount.shared.validToken()
                    let check = await PSNAccount.shared.tokenCheck(token)
                    ConnectionLog.add("psn token check: \(check)")
                    if Task.isCancelled || self.stopped { return }
                    await MainActor.run { link.state = .connecting }
                    self.openSession(psnToken: token)
                } catch {
                    ConnectionLog.add("PSN token: \(error.localizedDescription)")
                    await MainActor.run { link.state = .failed(error.localizedDescription) }
                }
                return
            }

            // عن بعد بدون رد على الاستعلام: لا نعرف حالته، نجرّب الاتصال مباشرة
            // (قد يكون منفذ الاكتشاف 9302 غير مفتوح، والبث يعمل على 9295–9297).
            let skipWake = route == .remoteHost && status == nil
            // 1) إيقاظ الجهاز إذا كان في وضع الراحة
            if !skipWake && status?.awake != true {
                await MainActor.run { link.state = .waking }
                _ = self.host.withCString { host in
                    self.console.registKey.withCString { key in nova_wakeup(host, key, self.console.ps5) }
                }
                var awake = false
                for _ in 0..<20 {
                    try? await Task.sleep(for: .seconds(1.5))
                    if Task.isCancelled || self.stopped { return }
                    if await PS5Discovery.query(host: self.host, timeout: 1.2)?.awake == true { awake = true; break }
                }
                guard awake else {
                    await MainActor.run { link.state = .failed("الجهاز لم يستيقظ. شغّله يدويًا وتأكد من تفعيل «البقاء متصلًا بالإنترنت» في إعدادات وضع الراحة.") }
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
            if Task.isCancelled || self.stopped { return }
            await MainActor.run { link.state = .connecting }
            self.openSession(psnToken: nil)
        }
    }

    func stop() {
        stopped = true
        task?.cancel()
        gameWatcher?.cancel()
        controller.stop()
        haptics.stop()
        mic.stop()
        AdaptiveTriggers.reset()
        audio.stop()
        GameProfiles.shared.sessionEnded()
        DispatchQueue.main.async { NameGlossary.shared.setGame(id: nil, name: nil) }
        let s = session
        session = nil
        let ref = selfRef
        selfRef = nil
        if let s { nova_session_cancel(s) }   // يوقف محاولة PSN الجارية فورًا
        sessionQueue.async {
            if let s { nova_session_free(s) }
            ref?.release()
        }
        DispatchQueue.main.async {
            let link = PS5Link.shared
            if case .streaming = link.state { link.state = .idle }
            if link.state.isBusy { link.state = .idle }
            link.micOn = false
            link.keyboardText = nil
            link.gameName = nil
        }
    }

    func setDucked(_ ducked: Bool) {
        audio.volume = ducked ? 0.25 : 1.0
    }

    func submitPin(_ pin: String) {
        guard let s = session else { return }
        _ = pin.withCString { nova_session_set_login_pin(s, $0) }
        PS5Link.shared.state = .connecting
    }

    func goHome() { if let s = session { _ = nova_session_go_home(s) } }
    func putToRest() { if let s = session { _ = nova_session_goto_bed(s) } }

    // MARK: - الدردشة الصوتية

    func setMic(_ on: Bool) {
        guard let s = session else { return }
        if on {
            mic.start { [weak self] samples, frames in
                guard let s = self?.session else { return }
                nova_session_mic_push(s, samples, frames)
            } completion: { [weak self] ok in
                guard let self, let s = self.session else { return }
                if ok {
                    _ = nova_session_set_mic(s, true)
                    PS5Link.shared.micOn = true
                } else {
                    PS5Link.shared.micOn = false
                }
            }
        } else {
            _ = nova_session_set_mic(s, false)
            mic.stop()
            PS5Link.shared.micOn = false
        }
    }

    // MARK: - لوحة مفاتيح الجهاز

    func keyboardChanged(_ text: String) {
        guard let s = session else { return }
        _ = text.withCString { nova_session_keyboard_set_text(s, $0) }
    }

    func keyboardDone(accept: Bool) {
        guard let s = session else { return }
        _ = accept ? nova_session_keyboard_accept(s) : nova_session_keyboard_reject(s)
        PS5Link.shared.keyboardText = nil
    }

    // MARK: - ملف إعدادات لكل لعبة

    /// يسأل الجهاز كل 10 ثوانٍ عن اللعبة المشغّلة (متاح عبر الشبكة المحلية والعنوان الخارجي).
    private func startGameWatcher() {
        guard route != .psn else { return }
        let host = self.host
        gameWatcher = Task { [weak self] in
            while !Task.isCancelled {
                if let c = await PS5Discovery.query(host: host, timeout: 2) {
                    let id = c.runningTitleID ?? ""
                    let name = c.runningAppName
                    await MainActor.run {
                        PS5Link.shared.gameName = name
                        GameProfiles.shared.gameDetected(titleID: id, name: name)
                        NameGlossary.shared.setGame(id: id, name: name)
                        ZoneStore.shared.setGame(id: id, name: name)
                    }
                }
                try? await Task.sleep(for: .seconds(10))
                if self?.stopped ?? true { return }
            }
        }
    }

    // MARK: - الجلسة

    private func openSession(psnToken: String?) {
        let remote = route != .lan
        let hevc = settings.streamHEVC && console.ps5
        let dec = VideoDecoder(hevc: hevc)
        dec.onFrame = { [weak self] pb in self?.onFrame?(pb) }
        decoder = dec

        var cfg = NovaConnectConfig()
        cfg.ps5 = console.ps5
        // عبر الإنترنت نستخدم جودة أخف تناسب سرعة رفع الراوتر في البيت
        cfg.resolution = Int32(remote ? min(settings.remoteResolution, settings.streamResolution) : settings.streamResolution)
        cfg.fps = Int32(remote ? settings.remoteFPS : settings.streamFPS)
        cfg.bitrate_kbps = Int32(remote ? min(settings.remoteBitrate, settings.streamBitrate) : settings.streamBitrate)
        cfg.hevc = hevc
        PS5Library.copy(Data(console.registKey.utf8), into: &cfg.regist_key)
        PS5Library.copy(console.rpKey, into: &cfg.rp_key)
        // عبر PSN يجب أن يكون رقم الحساب هو الحساب المسجّل دخوله
        let accountID = route == .psn ? (PSNAccount.shared.stored?.accountID ?? console.accountID) : console.accountID
        PS5Library.copy(accountID, into: &cfg.account_id)
        if route == .psn, let duid = console.duid.flatMap({ Data(hex: $0) }) {
            PS5Library.copy(duid, into: &cfg.duid)
        }

        var cb = NovaSessionCallbacks()
        let ref = Unmanaged.passRetained(self)
        selfRef = ref
        cb.user = ref.toOpaque()
        cb.on_log = { level, msg, _ in if let msg { PS5Library.log(level, String(cString: msg)) } }
        cb.on_connected = { user in
            guard let user else { return }
            let me = Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async {
                PS5Link.shared.state = .streaming
                me.controller.start()
                me.haptics.start(settings: me.settings)
                me.startGameWatcher()
                if me.settings.micAutoOn { me.setMic(true) }
            }
        }
        cb.on_quit = { reason, text, _ in
            var why = nova_quit_reason_string(reason).map { String(cString: $0) } ?? "سبب غير معروف"
            if let text { why += " — " + String(cString: text) }
            ConnectionLog.add("quit: reason \(reason) \(why)")
            DispatchQueue.main.async {
                if case .streaming = PS5Link.shared.state { PS5Link.shared.state = .ended(why) }
                else { PS5Link.shared.state = .failed(why) }
            }
        }
        cb.on_login_pin_request = { incorrect, _ in
            DispatchQueue.main.async { PS5Link.shared.state = .pinRequired(incorrect: incorrect) }
        }
        cb.on_rumble = { l, r, user in
            guard let user else { return }
            Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue().haptics.rumble(left: l, right: r)
        }
        cb.on_haptics = { samples, frames, user in
            guard let user, let samples else { return }
            Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue().haptics.haptics(samples, frames: Int(frames))
        }
        cb.on_trigger_effects = { typeL, l, typeR, r, user in
            guard let user, let l, let r else { return }
            let me = Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue()
            guard me.settings.adaptiveTriggers else { return }
            let left = AdaptiveTriggers.decode(type: typeL, Array(UnsafeBufferPointer(start: l, count: 10)))
            let right = AdaptiveTriggers.decode(type: typeR, Array(UnsafeBufferPointer(start: r, count: 10)))
            AdaptiveTriggers.set(left: left, right: right, scale: Float(me.settings.triggerStrength))
        }
        cb.on_keyboard = { kind, text, _ in
            let t = text.map { String(cString: $0) }
            DispatchQueue.main.async {
                let link = PS5Link.shared
                switch kind {
                case 0: link.keyboardText = t ?? ""
                case 1: if link.keyboardText != nil, let t { link.keyboardText = t }
                default: link.keyboardText = nil
                }
            }
        }
        cb.on_status = { text, _ in
            guard let text else { return }
            let raw = String(cString: text)
            ConnectionLog.add("status: \(raw)")
            let step: String
            switch raw {
            case "psn:upnp": step = "تجهيز الاتصال عبر الإنترنت…"
            case "psn:session": step = "الدخول إلى خوادم PlayStation…"
            case "psn:start": step = "إيقاظ الجهاز والوصول إليه…"
            case "psn:punch", "psn:data": step = "فتح طريق مباشر إلى الجهاز…"
            default: step = "اكتمل الاتصال، جارٍ بدء البث…"
            }
            DispatchQueue.main.async { PS5Link.shared.psnStep = step }
        }
        cb.on_video = { buf, size, _, _, user in
            guard let user, let buf else { return false }
            let me = Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue()
            return me.decoder?.decode(buf, count: size) ?? false
        }
        cb.on_audio_header = { channels, rate, frameSize, user in
            guard let user else { return }
            let me = Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue()
            me.audio.configure(channels: Int(channels), rate: Double(rate), frameSize: Int(frameSize))
        }
        cb.on_audio_frame = { buf, size, user in
            guard let user, let buf else { return }
            let me = Unmanaged<PS5StreamSource>.fromOpaque(user).takeUnretainedValue()
            me.audio.push(buf, count: size)
        }

        var err: Int32 = 0
        let hostString = route == .psn ? "psn" : host
        let tokenString = psnToken ?? ""
        let s: OpaquePointer? = hostString.withCString { host in
            tokenString.withCString { token in
                cfg.host = host   // المكتبة تنسخ العنوان والرمز داخليًا
                cfg.psn_token = psnToken == nil ? nil : token
                return withUnsafePointer(to: cfg) { c in
                    withUnsafePointer(to: cb) { b in nova_session_create(c, b, &err) }
                }
            }
        }
        guard let s else {
            ConnectionLog.add("session_create failed: \(err) \(PS5Library.errorText(err))")
            ref.release(); selfRef = nil
            DispatchQueue.main.async { PS5Link.shared.state = .failed(PS5Library.errorText(err)) }
            return
        }
        session = s
        controller.send = { [weak self] buttons, l2, r2, lx, ly, rx, ry in
            guard let s = self?.session else { return }
            _ = nova_session_set_controller(s, buttons, l2, r2, lx, ly, rx, ry)
        }
        let isPSN = route == .psn
        sessionQueue.async { [weak self] in
            if isPSN { nova_clear_last_http_error() }
            let started = nova_session_start(s)
            ConnectionLog.add("session_start: \(started) \(PS5Library.errorText(started))")
            var refused: Int?
            if isPSN {
                ConnectionLog.add("tls: chains verified by iOS = \(nova_tls_system_trust_count())")
                if let e = PS5Library.lastHTTPError() {
                    ConnectionLog.add("psn refused: \(e.text)")
                    refused = e.code
                    // سوني بتحدد كم لازم نستنى بعد الرفض: نحترمه
                    if e.code == 403, let minWait = Self.retryInterval(in: e.text) {
                        PSNAccount.shared.noteRefused(retryMinSeconds: minWait)
                        ConnectionLog.add("psn: waiting \(minWait)s before the next internet attempt")
                    }
                }
            }
            guard started != 0, let self, !self.stopped else { return }
            // الرمز انتهى (401): نجدد تسجيل الدخول ونعيد المحاولة مرة واحدة.
            // 403 ما بينعاد فورًا: سوني بتطوّل الحظر إذا عدنا قبل الوقت يلي طلبته.
            if isPSN, refused == 401, !self.psnRetried {
                self.psnRetried = true
                ConnectionLog.add("psn: HTTP 401, refreshing the sign-in and retrying once")
                DispatchQueue.main.async { self.retryPSNWithFreshToken() }
                return
            }
            Task { [weak self] in
                guard let self else { return }
                let message = await self.psnFailureMessage(started: started, isPSN: isPSN, refused: refused)
                await MainActor.run { PS5Link.shared.state = .failed(message) }
            }
        }
    }

    /// يحرر الجلسة الفاشلة ويعيد الاتصال عبر PSN برمز دخول جديد من سوني.
    private func retryPSNWithFreshToken() {
        guard !stopped else { return }
        let s = session
        session = nil
        let ref = selfRef
        selfRef = nil
        sessionQueue.async {
            if let s { nova_session_free(s) }
            ref?.release()
        }
        PS5Link.shared.psnStep = "تجديد تسجيل الدخول إلى PlayStation…"
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let token = try await PSNAccount.shared.validToken(forceRefresh: true)
                let check = await PSNAccount.shared.tokenCheck(token)
                ConnectionLog.add("psn token check (refreshed): \(check)")
                if Task.isCancelled || self.stopped { return }
                self.openSession(psnToken: token)
            } catch {
                ConnectionLog.add("PSN token refresh: \(error.localizedDescription)")
                await MainActor.run { PS5Link.shared.state = .failed(error.localizedDescription) }
            }
        }
    }

    /// يقرأ X-PSN-RETRY-INTERVAL-MIN (ثواني) من ترويسات الرفض.
    static func retryInterval(in text: String) -> Int? {
        guard let r = text.range(of: "X-PSN-RETRY-INTERVAL-MIN:", options: .caseInsensitive) else { return nil }
        let digits = text[r.upperBound...].drop { $0 == " " }.prefix { $0.isNumber }
        return Int(digits)
    }

    private func psnFailureMessage(started: Int32, isPSN: Bool, refused: Int?) async -> String {
        guard isPSN else { return PS5Library.errorText(started) }
        var text: String
        if refused == 403 {
            let wait = PSNAccount.shared.cooldownRemaining
            text = "خوادم PlayStation رفضت الاتصال (403)"
                + (wait > 0 ? " وطلبت الانتظار \(max(1, (wait + 59) / 60)) دقيقة قبل المحاولة الجاية." : ".")
                + " إذا تكرر بعد الانتظار، سجّل خروج من حساب PlayStation وادخل من جديد."
        } else if refused == 401 {
            text = "سوني رفضت تسجيل الدخول (401) حتى بعد تجديده. سجّل خروج من حساب PlayStation وادخل من جديد."
        } else {
            text = "تعذر الوصول عبر خوادم PlayStation (\(PS5Library.errorText(started))). تأكد أن الجهاز مسجّل على نفس الحساب وأن «البقاء متصلًا بالإنترنت» مفعّل."
        }
        // مع «فرض الاتصال عبر الإنترنت»: إن كان الجهاز يرد على الشبكة نفسها فالأسهل الاتصال المباشر
        if settings.remoteForce, let local = await PS5Discovery.query(host: console.host, timeout: 1.2) {
            ConnectionLog.add("lan query \(console.host) -> \(local.awake ? "awake" : "rest") (after psn failure)")
            text += "\n\nجهازك ظاهر على نفس الشبكة: أطفئ «فرض الاتصال عبر الإنترنت» من الإعدادات ليتصل مباشرة."
        }
        return text
    }
}
