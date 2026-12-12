import Foundation
import CoreVideo
import Translation

/// مصدر صورة: مشهد تجريبي، فيديو، أو (لاحقًا) بث البلايستيشن.
/// نص مترجم جاهز للرسم مكان النص الأصلي.
struct OverlayBlock: Identifiable, Equatable {
    let id: String
    var kind: ZoneKind
    var box: CGRect
    var lineCount: Int
    var lineHeight: CGFloat
    var align: BlockAlign
    var style: TextStyle
    var runs: [ArabicRun]
    var original: String
}

protocol StreamSource: AnyObject {
    var name: String { get }
    var onFrame: ((CVPixelBuffer) -> Void)? { get set }
    func start()
    func stop()
    func setDucked(_ ducked: Bool)
}

/// القلب: يوزّع الفريمات على شاشات الرسم، ويشغّل الترجمة والدبلجة.
final class StreamEngine: ObservableObject {
    static let shared = StreamEngine()

    @Published private(set) var isRunning = false
    @Published private(set) var sourceName = ""
    @Published private(set) var stats = RenderStats()
    @Published private(set) var originalLine = ""
    @Published private(set) var arabicLine = ""
    @Published private(set) var translationStatus = ""
    /// مكان نص الحوار الأصلي على الشاشة (نسبة من صورة اللعبة).
    @Published private(set) var originalBox: CGRect = .zero
    /// الحوار المترجم مع ألوان الأسماء (لوضع الفقاعة).
    @Published private(set) var subtitleRuns: [ArabicRun] = []
    /// كل النصوص المترجمة بمكانها، لكل منطقة.
    @Published private(set) var overlay: [ZoneKind: [OverlayBlock]] = [:]
    /// الترجمة بدون أسماء المتكلمين (للدبلجة).
    private(set) var spokenLine = ""
    /// قراءة مباشرة لكل الشاشة (لشاشة المناطق).
    @Published private(set) var ocrPreview: [OCRLine] = []
    @Published private(set) var ocrRate = 0           // قراءات الحوار الفعلية بالثانية
    var previewOCR = false {
        didSet {
            if previewOCR {
                ocr.onPreview = { [weak self] lines in
                    DispatchQueue.main.async { self?.ocrPreview = lines }
                }
            } else {
                ocr.onPreview = nil
                ocrPreview = []
            }
        }
    }
    /// خطوة معالج معايرة الألوان المعروضة على النظارة (يقرأها خيط الرسم).
    var caProbe: CAProbe? {
        get { probeLock.lock(); defer { probeLock.unlock() }; return _caProbe }
        set { probeLock.lock(); _caProbe = newValue; probeLock.unlock() }
    }
    private let probeLock = NSLock()
    private var _caProbe: CAProbe?
    private var latestFrame: CVPixelBuffer?
    @Published var calibrationMode = false {
        didSet { calibrationMode ? startCalibration() : stopCalibration() }
    }

    private(set) var source: StreamSource?
    private let renderersLock = NSLock()
    private let renderers = NSHashTable<Renderer>.weakObjects()

    let ocr = SubtitleReader()
    /// ذكاء Apple للفيديو (تجريبي): توليد فريمات وترقية لـ 4K، بيفحص الجهاز أول كل جلسة وبيرجع للعادي إذا ما لحّق.
    let appleAI = AppleVideoAI()
    let dubber = ArabicDubber()

    private var calibrationTimer: DispatchSourceTimer?
    private lazy var calibrationFrame: CVPixelBuffer? = CalibrationPattern.make(width: 1920, height: 1080)

    private init() {
        dubber.onSpeakingChanged = { [weak self] speaking in
            self?.source?.setDucked(speaking)
        }
        appleAI.deliver = { [weak self] frames, generated, upscaled in
            self?.broadcast(frames, generated: generated, upscaled: upscaled)
        }
    }

    // MARK: - الشاشات

    func attach(_ r: Renderer) {
        renderersLock.lock(); renderers.add(r); renderersLock.unlock()
    }

    func detach(_ r: Renderer) {
        renderersLock.lock(); renderers.remove(r); renderersLock.unlock()
    }

    private func broadcast(_ pb: CVPixelBuffer) {
        renderersLock.lock()
        let list = renderers.allObjects
        renderersLock.unlock()
        for r in list { r.enqueue(pb) }
    }

    private func broadcast(_ frames: [CVPixelBuffer], generated: Bool, upscaled: Bool) {
        renderersLock.lock()
        let list = renderers.allObjects
        renderersLock.unlock()
        for r in list { r.enqueue(frames, generated: generated, upscaled: upscaled) }
    }

    func report(_ s: RenderStats) {
        // نعرض إحصائيات النظارة إن كانت متصلة، وإلا شاشة الآيفون
        DispatchQueue.main.async {
            if s.isExternal || SystemMonitor.shared.externalDisplay == nil { self.stats = s }
        }
    }

    // MARK: - التشغيل

    func start(_ src: StreamSource) {
        stop()
        _ = ZoneStore.shared   // يتجهز على الخيط الرئيسي قبل ما يقرأه خيط الفيديو
        source = src
        src.onFrame = { [weak self] pb in self?.handle(pb) }
        src.start()
        sourceName = src.name
        isRunning = true
    }

    func stop() {
        source?.stop()
        appleAI.reset()
        DispatchQueue.main.async { self.ocrRate = 0 }
        source = nil
        isRunning = false
        originalLine = ""
        arabicLine = ""
        subtitleRuns = []
        overlay = [:]
        originalBox = .zero
        dubber.stop()
        saveLastFrame()
        TranslationMemory.shared.flush()
    }

    /// آخر صورة من اللعبة تصير خلفية شاشة المناطق.
    func saveLastFrame() {
        probeLock.lock()
        let pb = latestFrame
        latestFrame = nil
        probeLock.unlock()
        guard let pb else { return }
        DispatchQueue.global(qos: .utility).async { ZoneStore.shared.storeFrame(pb) }
    }

    private func handle(_ pb: CVPixelBuffer) {
        if calibrationMode { return }
        let s = AppSettings.shared.current
        let hot = s.thermalAware && ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        // ذكاء Apple بيسلّم الفريم بنفسه (بعد ما يولّد الوسطي أو يرقّيه)، وإلا منعرضه مباشرة
        let want = AppleVideoAI.Want(frames: s.appleFrameGen && s.frameGen, upscale: s.appleUpscale && s.upscale)
        let viaAI = (want.frames || want.upscale) && !hot && appleAI.submit(pb, want: want)
        if !viaAI { broadcast(pb) }
        probeLock.lock(); latestFrame = pb; probeLock.unlock()
        if s.translate || s.dub || previewOCR {
            let timing = SubtitleTiming(rate: s.subReadRate, appearDelay: s.subAppearDelay,
                                        minShow: s.subMinShow, hold: s.subHold)
            ocr.process(pb, layout: ZoneStore.shared.active, screenText: s.translate && s.translateScreenText, timing: timing)
            publishOCRRate()
        }
    }

    private var lastRatePublish: CFAbsoluteTime = 0
    /// مرة بالثانية: كم مرة انقرأ الحوار فعليًا (يبين بإعدادات الترجمة).
    private func publishOCRRate() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastRatePublish >= 1 else { return }
        lastRatePublish = now
        let rate = ocr.measuredRate
        DispatchQueue.main.async { if self.ocrRate != rate { self.ocrRate = rate } }
    }

    // MARK: - الترجمة (على الجهاز عبر إطار Translation من آبل)

    func runTranslation(_ session: TranslationSession) async {
        GameText.shared.syncMode()
        GameTextTranslator.shared.setStreaming(true)
        defer { GameTextTranslator.shared.setStreaming(false) }
        await MainActor.run { self.translationStatus = "جارٍ تجهيز الترجمة العربية…" }
        do {
            try await session.prepareTranslation()
            await MainActor.run { self.translationStatus = "" }
        } catch {
            await MainActor.run { self.translationStatus = "لازم تنزيل اللغة العربية للترجمة" }
        }

        ocr.isKnown = { block in
            NameDetector.segments(block.lines.map(\.text))
                .allSatisfy {
                    let t = StreamEngine.prepared($0.text)
                    return TranslationMemory.shared.knows(t) || GameText.shared.knows(t)
                }
        }
        let stream = ocr.makeStream()
        for await read in stream {
            if Task.isCancelled { break }
            if read.isEmpty {
                await MainActor.run { self.clear(read.kind) }
                continue
            }
            let s = AppSettings.shared.current

            // فقرات ← مقاطع حوار (اسم المتكلم لحاله)
            var segsPerBlock: [[DialogueSegment]] = []
            for b in read.blocks {
                // أرقام ورموز بس (عداد الطلقات، المسافة): ما في شي يترجم
                if !b.text.contains(where: { $0.isLetter }) { segsPerBlock.append([]); continue }
                if read.kind == .map && Self.looksLikePlaceNames(b.text) { segsPerBlock.append([]); continue }
                segsPerBlock.append(NameDetector.segments(b.lines.map(\.text)))
            }
            // نتعلم الأسماء من الحوار فقط (القوائم والتلميحات مليانة كلمات بحرف كبير)
            if s.autoDetectNames && read.kind == .subtitles {
                let found = NameDetector.candidates(segsPerBlock.flatMap { $0 })
                if !found.isEmpty { await MainActor.run { NameGlossary.shared.learn(found) } }
            }
            let names = await MainActor.run { s.protectNames ? NameGlossary.shared.active : [] }
            ocr.customWords = names.map(\.original)

            let texts = segsPerBlock.flatMap { $0 }.map(\.text)
            let translated = await translateBatch(texts, names: names, session: session)

            var idx = 0
            var blocks: [OverlayBlock] = []
            var spoken: [String] = []
            var allRuns: [ArabicRun] = []
            for (bi, b) in read.blocks.enumerated() {
                var runs: [ArabicRun] = []
                let latin = s.namesLatin
                for seg in segsPerBlock[bi] {
                    let ar = translated[idx]
                    idx += 1
                    // الترجمة رجعت بلا ولا حرف عربي (اسم أو كود): نخلي الأصل ظاهر
                    guard let ar, ar.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) else { continue }
                    if !runs.isEmpty { runs.append(ArabicRun(text: "\n", color: nil)) }
                    // اسم إنجليزي بأول السطر: نثبّت الاتجاه من اليمين لحتى ما ينعكس السطر العربي
                    if latin { runs.append(ArabicRun(text: "\u{200F}", color: nil)) }
                    if let sp = seg.speaker {
                        let e = names.first { $0.original.lowercased() == sp.lowercased() }
                        let shown = latin ? (e?.original ?? Transliterator.displayCase(sp)) : (e?.arabic ?? Transliterator.arabic(sp))
                        runs.append(ArabicRun(text: shown, color: e?.colorIndex ?? NameColors.auto(for: sp)))
                        runs.append(ArabicRun(text: ": ", color: nil))
                    }
                    runs += ArabicRun.colorize(ar, names: names, latin: latin)
                    // الصوت العربي ما بيقرا حروف إنجليزية: للدبلجة منكتب الاسم بالعربي
                    spoken.append(latin ? NameShield.patchLatin(ar, names: names, toArabic: true) : ar)
                }
                guard !runs.isEmpty else { continue }
                blocks.append(OverlayBlock(id: "\(read.kind.rawValue)-\(bi)-\(TranslationMemory.norm(b.text))",
                                           kind: read.kind, box: b.box, lineCount: b.lines.count,
                                           lineHeight: b.lineHeight, align: b.align, style: b.style,
                                           runs: runs, original: b.text))
                if !allRuns.isEmpty { allRuns.append(ArabicRun(text: "\n", color: nil)) }
                allRuns += runs
            }
            guard !blocks.isEmpty else {
                await MainActor.run { self.clear(read.kind) }
                continue
            }
            let original = read.blocks.map(\.text).joined(separator: "\n")
            let box = read.blocks.dropFirst().reduce(read.blocks[0].box) { $0.union($1.box) }
            let spokenText = spoken.joined(separator: " ")
            let kind = read.kind
            let shown = allRuns
            await MainActor.run {
                self.overlay[kind] = blocks
                guard kind == .subtitles else { return }
                let changed = self.spokenLine != spokenText
                self.originalLine = original
                self.arabicLine = ArabicRun.plain(shown)
                self.subtitleRuns = shown
                self.spokenLine = spokenText
                self.originalBox = box
                if changed && AppSettings.shared.value.dub { self.dubber.speak(spokenText) }
            }
        }
    }

    private func clear(_ kind: ZoneKind) {
        overlay[kind] = nil
        if kind == .subtitles {
            originalLine = ""
            arabicLine = ""
            subtitleRuns = []
            spokenLine = ""
            originalBox = .zero
        }
    }

    /// نص بحروف كبيرة كله يتحول لحالة جملة أولًا (ترجمته أدق).
    static func prepared(_ raw: String) -> String {
        Transliterator.isMostlyUppercase(raw) ? Transliterator.sentenceCase(raw) : raw
    }

    /// أسماء أماكن أو أرقام بس (مربع الخريطة): ما بتنترجم.
    static func looksLikePlaceNames(_ t: String) -> Bool {
        let words = t.split(separator: " ").filter { $0.first?.isLetter == true }
        guard !words.isEmpty else { return true }
        return words.allSatisfy { $0.first?.isUppercase == true }
    }

    /// يترجم كل المقاطع دفعة وحدة: القاموس ونص اللعبة والذاكرة أولًا (فوري)، والباقي بطلب واحد لآبل.
    private func translateBatch(_ texts: [String], names: [NameEntry], session: TranslationSession) async -> [String?] {
        var out = [String?](repeating: nil, count: texts.count)
        let latin = AppSettings.shared.current.namesLatin
        let gameOn = AppSettings.shared.current.gameTextOn
        struct Pending {
            var index: Int
            var source: String          // يلي منبعته لآبل (بعد حماية الأسماء)
            var shield: NameShield.Shielded?
            var prepared: String        // كما انقرا من الشاشة (مفتاح الذاكرة)
            var english: String         // الإنجليزي الصحيح (من نص اللعبة إذا القراءة كانت غلط)
        }
        var pending: [Pending] = []
        for (i, raw) in texts.enumerated() {
            let prepared = Self.prepared(raw)
            if let d = UIPhrases.lookup(prepared) { out[i] = d; continue }
            if gameOn, let g = GameText.shared.exact(prepared) { out[i] = g; continue }
            if let m = TranslationMemory.shared.lookup(prepared, names: names) { out[i] = m; continue }
            var english = prepared
            if gameOn, let match = GameText.shared.find(prepared) {
                switch match {
                case .arabic(let a): out[i] = a
                case .corrected(let en): english = en
                }
                if out[i] != nil { continue }
            }
            let sh = NameShield.shield(english, names: names)
            pending.append(Pending(index: i, source: sh?.text ?? english, shield: sh, prepared: prepared, english: english))
        }
        guard !pending.isEmpty else { return out }

        // نوقّف الترجمة المسبقة لحد ما نخلص (الحية أهم)
        GameTextTranslator.shared.liveBegin()
        defer { GameTextTranslator.shared.liveEnd() }

        var results: [String: String] = [:]
        let requests = pending.enumerated().map { k, p in
            TranslationSession.Request(sourceText: p.source, clientIdentifier: String(k))
        }
        if let responses = try? await session.translations(from: requests) {
            for r in responses {
                if let id = r.clientIdentifier { results[id] = r.targetText }
            }
        }
        for (k, p) in pending.enumerated() {
            var target = results[String(k)]
            if target == nil { target = try? await session.translate(p.source).targetText }
            guard let t = target else { continue }
            var final: String?
            if let sh = p.shield {
                final = NameShield.restore(t, sh, latin: latin)
                if final == nil, let plain = try? await session.translate(p.english).targetText {
                    final = NameShield.patchLatin(plain, names: names, toArabic: !latin)
                }
            } else {
                final = NameShield.patchLatin(t, names: names, toArabic: !latin)
            }
            if let f = final {
                out[p.index] = f
                TranslationMemory.shared.store(p.prepared, arabic: f, names: names)
                if gameOn { GameText.shared.remember(english: p.english, arabic: f) }
            }
        }
        return out
    }

    // MARK: - شبكة المعايرة للنظارة

    private func startCalibration() {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(50))
        t.setEventHandler { [weak self] in
            guard let self, let frame = self.calibrationFrame else { return }
            self.broadcast(frame)
        }
        t.resume()
        calibrationTimer = t
    }

    private func stopCalibration() {
        calibrationTimer?.cancel()
        calibrationTimer = nil
    }
}
