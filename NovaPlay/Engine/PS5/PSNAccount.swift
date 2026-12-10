import Foundation
import Security
import SwiftUI
import WebKit

/// تسجيل الدخول إلى حساب PlayStation Network:
/// - يجلب رقم الحساب (Account ID) تلقائيًا للربط، بدل كتابته يدويًا.
/// - يوفر رمز الدخول (Token) اللازم للعب عبر الإنترنت من خلال خوادم سوني بدون إعداد الراوتر.
/// نفس طريقة الدخول التي يستخدمها chiaki-ng (صفحة دخول سوني الرسمية).
final class PSNAccount: ObservableObject {
    static let shared = PSNAccount()

    enum Auth {
        static let clientID = "ba495a24-818c-472b-b12d-ff231c1b5745"
        static let clientSecret = "mvaiZkRsAsI1IBkY"
        static let redirect = "https://remoteplay.dl.playstation.net/remoteplay/redirect"
        static let scope = "psn:clientapp referenceDataService:countryConfig.read pushNotification:webSocket.desktop.connect sessionManager:remotePlaySession.system.update"
        static let tokenURL = URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token")!

        /// رقم جهاز العميل (duid) بنفس شكل chiaki-ng: البادئة ثم 16 بايت عشوائية، 48 حرف.
        /// سوني تربط رمز الدخول فيه، والرمز يلي انعمل بدونه ترفضه خوادم الإشعارات بـ 403
        /// (فيشتغل الدخول وجلب الأجهزة، بس اللعب عن بعد لا).
        static func makeClientDUID() -> String {
            var bytes = [UInt8](repeating: 0, count: 16)
            if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
                for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
            }
            return "0000000700410080" + bytes.map { String(format: "%02x", $0) }.joined()
        }

        /// كل فتح لصفحة الدخول برقم duid جديد، متل chiaki-ng.
        static var loginURL: URL {
            var c = URLComponents(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!
            c.queryItems = [
                .init(name: "service_entity", value: "urn:service-entity:psn"),
                .init(name: "response_type", value: "code"),
                .init(name: "client_id", value: clientID),
                .init(name: "redirect_uri", value: redirect),
                .init(name: "scope", value: scope),
                .init(name: "request_locale", value: "ar"),
                .init(name: "ui", value: "pr"),
                .init(name: "service_logo", value: "ps"),
                .init(name: "layout_type", value: "popup"),
                .init(name: "smcid", value: "remoteplay"),
                .init(name: "prompt", value: "always"),
                .init(name: "PlatformPrivacyWs1", value: "minimal"),
                .init(name: "duid", value: makeClientDUID()),
            ]
            return c.url!
        }

        static var basicHeader: String {
            "Basic " + Data("\(clientID):\(clientSecret)".utf8).base64EncodedString()
        }
    }

    struct Stored: Codable {
        var accessToken: String
        var refreshToken: String
        var expiry: Date
        var accountID: Data      // 8 بايت little-endian
        var userID: String
        var withDUID: Bool? = nil   // الدخول انعمل برقم duid (الدخول القديم بدونه ما بيصلح للعب عن بعد)
    }

    enum PSNError: LocalizedError {
        case notSignedIn, badResponse(String)
        var errorDescription: String? {
            switch self {
            case .notSignedIn: return "سجّل الدخول إلى حساب PlayStation أولًا"
            case .badResponse(let s): return "رد غير متوقع من سوني: \(s)"
            }
        }
    }

    @Published private(set) var stored: Stored?
    var isSignedIn: Bool { stored != nil }
    /// مسجّل بالطريقة القديمة (بدون duid): الأجهزة بتنجلب بس سوني بترفض اللعب عن بعد، لازم دخول جديد.
    var needsRelogin: Bool { stored != nil && stored?.withDUID != true }

    /// بعد رفض 403 سوني بتطلب انتظار (X-PSN-RETRY-INTERVAL-MIN/MAX). المحاولة قبلها بتطوّل الحظر.
    @Published private(set) var cooldownUntil: Date?
    private static let cooldownKey = "nova.psn.cooldown"

    func noteRefused(retryMinSeconds: Int) {
        let until = Date().addingTimeInterval(TimeInterval(min(max(retryMinSeconds, 60), 3600)))
        UserDefaults.standard.set(until.timeIntervalSince1970, forKey: Self.cooldownKey)
        DispatchQueue.main.async { self.cooldownUntil = until }
    }

    func clearCooldown() {
        UserDefaults.standard.removeObject(forKey: Self.cooldownKey)
        DispatchQueue.main.async { self.cooldownUntil = nil }
    }

    /// كم ثانية باقي على انتهاء الانتظار (0 = مسموح).
    var cooldownRemaining: Int {
        let t = UserDefaults.standard.double(forKey: Self.cooldownKey)
        guard t > 0 else { return 0 }
        return max(0, Int(t - Date().timeIntervalSince1970))
    }
    var accountIDBase64: String? { stored?.accountID.base64EncodedString() }

    private init() {
        stored = Keychain.load()
        let t = UserDefaults.standard.double(forKey: Self.cooldownKey)
        if t > Date().timeIntervalSince1970 { cooldownUntil = Date(timeIntervalSince1970: t) }
    }

    // MARK: - تسجيل الدخول

    /// يكمل الدخول بعد أن تعيد صفحة سوني رمز التفويض (code).
    func complete(code: String) async throws {
        let token = try await tokenRequest(["grant_type": "authorization_code", "code": code])
        let userID = try await fetchUserID(accessToken: token.access)
        guard let id = UInt64(userID) else { throw PSNError.badResponse("user_id") }
        var le = id.littleEndian
        let accountID = Data(bytes: &le, count: 8)
        let s = Stored(accessToken: token.access, refreshToken: token.refresh,
                       expiry: Date().addingTimeInterval(TimeInterval(token.expires)), accountID: accountID, userID: userID,
                       withDUID: true)
        Keychain.save(s)
        clearCooldown()   // دخول جديد = صفحة جديدة عند سوني
        await MainActor.run { self.stored = s }
    }

    func signOut() {
        Keychain.delete()
        stored = nil
    }

    /// رمز صالح، يُجدَّد تلقائيًا إذا قارب على الانتهاء (أو دائمًا مع forceRefresh).
    func validToken(forceRefresh: Bool = false) async throws -> String {
        guard var s = stored else { throw PSNError.notSignedIn }
        if !forceRefresh && s.expiry.timeIntervalSinceNow > 120 { return s.accessToken }
        let t = try await tokenRequest(["grant_type": "refresh_token", "refresh_token": s.refreshToken])
        s.accessToken = t.access
        if !t.refresh.isEmpty { s.refreshToken = t.refresh }
        s.expiry = Date().addingTimeInterval(TimeInterval(t.expires))
        Keychain.save(s)
        let updated = s
        await MainActor.run { self.stored = updated }
        return s.accessToken
    }

    // MARK: - الشبكة

    private func tokenRequest(_ fields: [String: String]) async throws -> (access: String, refresh: String, expires: Int) {
        var all = fields
        all["scope"] = Auth.scope
        all["redirect_uri"] = Auth.redirect
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = all.map { k, v in "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)" }.joined(separator: "&")
        var req = URLRequest(url: Auth.tokenURL)
        req.httpMethod = "POST"
        req.setValue(Auth.basicHeader, forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String else {
            if (resp as? HTTPURLResponse)?.statusCode == 400 || (resp as? HTTPURLResponse)?.statusCode == 401 {
                await MainActor.run { self.signOut() }   // انتهت صلاحية الدخول: يلزم تسجيل جديد
                throw PSNError.notSignedIn
            }
            throw PSNError.badResponse(String(data: data, encoding: .utf8)?.prefix(120).description ?? "")
        }
        return (access, obj["refresh_token"] as? String ?? "", obj["expires_in"] as? Int ?? 3600)
    }

    /// للتشخيص فقط: يسأل سوني إن كان الرمز صالحًا ويحمل صلاحيات اللعب عن بعد.
    /// لا يُكتب الرمز نفسه ولا رقم الحساب في السجل.
    func tokenCheck(_ token: String) async -> String {
        var req = URLRequest(url: Auth.tokenURL.appendingPathComponent(token))
        req.setValue(Auth.basicHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 6
        let local = Int((stored?.expiry.timeIntervalSinceNow ?? 0) / 60)
        let reply = try? await URLSession.shared.data(for: req)
        guard let reply else { return "no reply, local=\(local)m" }
        let (data, resp) = reply
        var parts = ["HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)", "local=\(local)m",
                     "login=" + (needsRelogin ? "old(no duid)" : "duid")]
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return parts.joined(separator: " ")
        }
        let scopes: String
        if let s = obj["scopes"] as? String { scopes = s }
        else if let a = obj["scopes"] as? [String] { scopes = a.joined(separator: " ") }
        else if let s = obj["scope"] as? String { scopes = s }
        else { scopes = "" }
        if scopes.isEmpty {
            parts.append("scopes=?")
        } else {
            parts.append("push=" + (scopes.contains("pushNotification:webSocket.desktop.connect") ? "yes" : "NO"))
            parts.append("session=" + (scopes.contains("sessionManager:remotePlaySession.system.update") ? "yes" : "NO"))
        }
        if let exp = obj["expiration"] as? String { parts.append("expires=\(exp)") }
        for key in ["country_code", "country", "region", "error", "error_description"] {
            if let v = obj[key] as? String, !v.isEmpty { parts.append("\(key)=\(v.prefix(60))") }
        }
        if let sub = obj["is_sub_account"] as? Bool { parts.append("sub_account=\(sub)") }
        let hidden: Set<String> = ["user_id", "dcim_id", "online_id", "access_token", "refresh_token", "account_id", "device_id"]
        parts.append("keys=" + obj.keys.filter { !hidden.contains($0) }.sorted().joined(separator: ","))
        return parts.joined(separator: " ")
    }

    private func fetchUserID(accessToken: String) async throws -> String {
        var req = URLRequest(url: Auth.tokenURL.appendingPathComponent(accessToken))
        req.setValue(Auth.basicHeader, forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PSNError.badResponse("account")
        }
        if let s = obj["user_id"] as? String { return s }
        if let n = obj["user_id"] as? NSNumber { return n.stringValue }
        throw PSNError.badResponse("user_id")
    }

    // MARK: - أجهزة الحساب

    /// يجلب أجهزة البلايستيشن المسجلة على الحساب ويحفظها كأجهزة «عبر PSN» (لا تحتاج ربطًا محليًا).
    func refreshConsoles() async throws -> Int {
        let token = try await validToken()
        PS5Library.ensureInitialized()
        var found: [(String, Data, Bool)] = []
        for ps5 in [true, false] {
            let list: [(String, Data, Bool)] = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    var devs = [NovaPsnDevice](repeating: NovaPsnDevice(), count: 16)
                    var count: Int32 = 0
                    let err = token.withCString { nova_psn_list_devices($0, ps5, &devs, 16, &count) }
                    guard err == 0 else { cont.resume(returning: []); return }
                    let out = devs.prefix(Int(count)).map { d in
                        (PS5Library.string(from: d.name), PS5Library.data(from: d.duid), d.ps5)
                    }
                    cont.resume(returning: out)
                }
            }
            found += list
        }
        guard let accountID = stored?.accountID else { throw PSNError.notSignedIn }
        await MainActor.run {
            for (name, duid, ps5) in found {
                PairedConsoles.shared.upsertPSN(name: name, duid: duid.hexString, ps5: ps5, accountID: accountID)
            }
        }
        return found.count
    }

    // MARK: - التخزين الآمن

    private enum Keychain {
        static let service = "nova.play.psn"
        static var base: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: service,
             kSecAttrAccount as String: "account"]
        }
        static func save(_ s: Stored) {
            guard let data = try? JSONEncoder().encode(s) else { return }
            SecItemDelete(base as CFDictionary)
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
        static func load() -> Stored? {
            var q = base
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return try? JSONDecoder().decode(Stored.self, from: data)
        }
        static func delete() { SecItemDelete(base as CFDictionary) }
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        var bytes = [UInt8]()
        var chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        while !chars.isEmpty {
            guard let b = UInt8(String(chars.prefix(2)), radix: 16) else { return nil }
            bytes.append(b)
            chars.removeFirst(2)
        }
        self.init(bytes)
    }
}

// MARK: - شاشة تسجيل الدخول

struct PSNLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var error: String?
    var onDone: (() -> Void)?

    var body: some View {
        NavigationStack {
            ZStack {
                PSNWebView { code in
                    working = true
                    Task {
                        do {
                            try await PSNAccount.shared.complete(code: code)
                            _ = try? await PSNAccount.shared.refreshConsoles()
                            await MainActor.run { onDone?(); dismiss() }
                        } catch {
                            await MainActor.run { working = false; self.error = error.localizedDescription }
                        }
                    }
                }
                if working {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    ProgressView("جارٍ إكمال الدخول…").tint(.white).foregroundStyle(.white)
                }
            }
            .navigationTitle("حساب PlayStation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } } }
            .alert("تعذر تسجيل الدخول", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("حسنًا", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }
}

/// صفحة دخول سوني الرسمية. عند التحويل إلى صفحة الـ redirect نأخذ رمز التفويض ونغلق الصفحة.
private struct PSNWebView: UIViewRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()   // لا نحتفظ بكوكيز سوني
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: PSNAccount.Auth.loginURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, url.absoluteString.hasPrefix(PSNAccount.Auth.redirect) {
                decisionHandler(.cancel)
                if !done, let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "code" })?.value {
                    done = true
                    onCode(code)
                }
                return
            }
            decisionHandler(.allow)
        }
    }
}
