import Foundation

/// ربط الآيفون بالبلايستيشن برمز الثمانية أرقام من الجهاز.
enum PS5Pairing {
    enum Failure: Error, LocalizedError {
        case invalidAccountID, invalidPIN, start(String), rejected, canceled
        var errorDescription: String? {
            switch self {
            case .invalidAccountID: return "رقم حساب PSN غير صحيح (8 بايت Base64 أو رقم عشري)."
            case .invalidPIN: return "الرمز يجب أن يكون 8 أرقام."
            case .start(let m): return "تعذر بدء الربط: \(m)"
            case .rejected: return "رفض الجهاز الربط. تأكد من الرمز (صالح لدقائق فقط) ومن رقم الحساب."
            case .canceled: return "تم إلغاء الربط."
            }
        }
    }

    private final class Box {
        let completion: (Result<PairedConsole, Failure>) -> Void
        let host: String
        let accountID: Data
        let ps5: Bool
        var regist: OpaquePointer?
        init(host: String, accountID: Data, ps5: Bool, completion: @escaping (Result<PairedConsole, Failure>) -> Void) {
            self.host = host; self.accountID = accountID; self.ps5 = ps5; self.completion = completion
        }
    }

    /// استدعِها من الخيط الرئيسي.
    static func pair(host: String, ps5: Bool, accountIDText: String, pinText: String,
                     completion: @escaping (Result<PairedConsole, Failure>) -> Void) {
        guard let account = PSNAccountID.parse(accountIDText) else { completion(.failure(.invalidAccountID)); return }
        let digits = pinText.filter(\.isNumber)
        guard digits.count == 8, let pin = UInt32(digits) else { completion(.failure(.invalidPIN)); return }

        PS5Library.ensureInitialized()
        let box = Box(host: host, accountID: account, ps5: ps5, completion: completion)
        let user = Unmanaged.passRetained(box).toOpaque()
        var err: Int32 = 0

        let regist: OpaquePointer? = host.withCString { hostPtr in
            [UInt8](account).withUnsafeBufferPointer { acc in
                nova_regist_start(hostPtr, ps5, acc.baseAddress, pin, { result, hostInfo, user in
                    guard let user else { return }
                    let box = Unmanaged<Box>.fromOpaque(user).takeUnretainedValue()
                    var console: PairedConsole?
                    if result == Int32(NOVA_REGIST_OK.rawValue), let h = hostInfo?.pointee {
                        console = PairedConsole(host: box.host,
                                                nickname: PS5Library.string(from: h.nickname),
                                                registKey: PS5Library.string(from: h.regist_key),
                                                rpKey: PS5Library.data(from: h.rp_key),
                                                accountID: box.accountID,
                                                ps5: box.ps5,
                                                mac: PS5Library.data(from: h.server_mac).map { String(format: "%02X", $0) }.joined(separator: ":"))
                    }
                    let canceled = result == Int32(NOVA_REGIST_CANCELED.rawValue)
                    DispatchQueue.main.async {
                        let b = Unmanaged<Box>.fromOpaque(user).takeRetainedValue()
                        if let console { b.completion(.success(console)) }
                        else { b.completion(.failure(canceled ? .canceled : .rejected)) }
                        let r = b.regist
                        DispatchQueue.global().async { nova_regist_free(r) }
                    }
                }, { level, msg, _ in
                    if let msg { PS5Library.log(level, String(cString: msg)) }
                }, user, &err)
            }
        }
        if let regist {
            box.regist = regist
        } else {
            Unmanaged<Box>.fromOpaque(user).release()
            completion(.failure(.start(PS5Library.errorText(err))))
        }
    }
}

/// سجل الاتصال: آخر 400 سطر من محاولة الاتصال الأخيرة، يُنسخ من شاشة الخطأ لمعرفة السبب.
enum ConnectionLog {
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func add(_ msg: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append("\(clock.string(from: Date())) \(msg)")
        if lines.count > 400 { lines.removeFirst(lines.count - 400) }
    }

    static func clear() {
        lock.lock(); defer { lock.unlock() }
        lines.removeAll()
    }

    static var text: String {
        lock.lock(); defer { lock.unlock() }
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        return (["NOVA Play \(version) — iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"] + lines)
            .joined(separator: "\n")
    }
}

/// أدوات مشتركة للتعامل مع مكتبة الاتصال.
enum PS5Library {
    private static let once: Void = {
        _ = nova_lib_init()
        // شهادات الجذر للاتصال الآمن بخوادم سوني (PSN)
        if let ca = Bundle.main.path(forResource: "cacert", ofType: "pem") { nova_set_ca_file(ca) }
    }()
    static func ensureInitialized() { _ = once }

    static func errorText(_ code: Int32) -> String {
        guard let p = nova_error_string(code) else { return "خطأ \(code)" }
        return String(cString: p)
    }

    /// آخر طلب رفضه خادم سوني (رمز HTTP مع ترويسات غير حساسة) لسجل الاتصال.
    static func lastHTTPError() -> (code: Int, text: String)? {
        var buf = [CChar](repeating: 0, count: 900)
        let code = Int(nova_last_http_error(&buf, Int32(buf.count)))
        guard code > 0 else { return nil }
        let text = buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return (code, text)
    }

    static func log(_ level: Int32, _ msg: String) {
        let tag: String
        switch level {
        case 1: tag = "E"
        case 2: tag = "W"
        case 4: tag = "I"
        default: tag = "\(level)"
        }
        ConnectionLog.add("[\(tag)] \(msg)")
        #if DEBUG
        print("[PS5 \(tag)] \(msg)")
        #endif
    }

    /// يحوّل مصفوفة C ثابتة (tuple) إلى نص.
    static func string<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    static func data<T>(from tuple: T) -> Data {
        withUnsafeBytes(of: tuple) { Data($0) }
    }

    /// ينسخ بايتات إلى مصفوفة C ثابتة (tuple).
    static func copy<T>(_ data: Data, into tuple: inout T) {
        withUnsafeMutableBytes(of: &tuple) { dst in
            dst.initializeMemory(as: UInt8.self, repeating: 0)
            let n = min(dst.count, data.count)
            data.prefix(n).withUnsafeBytes { src in
                dst.baseAddress?.copyMemory(from: src.baseAddress!, byteCount: n)
            }
        }
    }
}
