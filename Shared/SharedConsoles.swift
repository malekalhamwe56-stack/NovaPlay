import Foundation
import Network
import Security

/// كود مشترك بين التطبيق والودجت: قراءة الأجهزة المربوطة من سلسلة المفاتيح المشتركة، وإيقاظ الجهاز.
/// الودجت لا يحتاج مكتبة chiaki: رسالة الإيقاظ بسيطة ونرسلها مباشرة.

/// نسخة خفيفة من بيانات الجهاز (نفس مفاتيح JSON التي يحفظها التطبيق).
struct ConsoleRef: Codable, Identifiable, Hashable {
    var id: UUID
    var host: String
    var nickname: String
    var registKey: String
    var ps5: Bool
    var remoteHost: String?
    var duid: String?

    var displayName: String { nickname.isEmpty ? "PlayStation" : nickname }
    var canWake: Bool { !host.isEmpty && !registKey.isEmpty }
}

enum SharedStore {
    static let service = "nova.play.consoles"
    static let account = "paired"

    /// مجموعة سلسلة المفاتيح المشتركة مع الودجت (من Info.plist: $(AppIdentifierPrefix)…shared).
    static var accessGroup: String? {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "NovaKeychainGroup") as? String,
              !g.isEmpty, !g.contains("$(") else { return nil }
        return g
    }

    static func loadData() -> Data? {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        if let g = accessGroup { q[kSecAttrAccessGroup as String] = g }
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data { return d }
        // نسخة قديمة محفوظة قبل المجموعة المشتركة
        q.removeValue(forKey: kSecAttrAccessGroup as String)
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data { return d }
        return nil
    }

    static func saveData(_ data: Data) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if let g = accessGroup {
            add[kSecAttrAccessGroup as String] = g
            if SecItemAdd(add as CFDictionary, nil) == errSecSuccess { return }
            add.removeValue(forKey: kSecAttrAccessGroup as String)   // بدون المجموعة إن لم تكن مفعّلة
        }
        SecItemAdd(add as CFDictionary, nil)
    }

    static func consoles() -> [ConsoleRef] {
        guard let d = loadData() else { return [] }
        return (try? JSONDecoder().decode([ConsoleRef].self, from: d)) ?? []
    }
}

enum NovaLinks {
    /// novaplay://play?id=…  يفتح التطبيق ويبدأ اللعب على الجهاز مباشرة.
    static func play(_ id: UUID?) -> URL {
        var c = URLComponents()
        c.scheme = "novaplay"; c.host = "play"
        if let id { c.queryItems = [URLQueryItem(name: "id", value: id.uuidString)] }
        return c.url!
    }
}

/// يرسل رسالة الإيقاظ (نفس بروتوكول التشغيل عن بعد) إلى الجهاز في البيت، وإلى العنوان الخارجي إن وجد.
enum ConsoleWaker {
    static func wake(_ c: ConsoleRef) async -> Bool {
        guard c.canWake, let credential = UInt64(c.registKey, radix: 16) else { return false }
        let version = c.ps5 ? "00030010" : "00020020"
        let port: UInt16 = c.ps5 ? 9302 : 987
        let msg = "WAKEUP * HTTP/1.1\nclient-type:vr\nauth-type:R\nmodel:w\napp-type:r\nuser-credential:\(credential)\ndevice-discovery-protocol-version:\(version)\n"
        var hosts = [c.host]
        if let r = c.remoteHost, !r.isEmpty { hosts.append(r) }
        var any = false
        for h in hosts {
            if await send(Data(msg.utf8), host: h, port: port) { any = true }
        }
        return any
    }

    private static func send(_ data: Data, host: String, port: UInt16) async -> Bool {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
            var done = false
            let lock = NSLock()
            func finish(_ ok: Bool) {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: ok)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: data, completion: .contentProcessed { err in finish(err == nil) })
                case .failed, .cancelled:
                    finish(false)
                default: break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { finish(false) }
        }
    }
}
