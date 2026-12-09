import Foundation
import Network

/// يكتشف جهاز البلايستيشن على الشبكة المحلية ويعرض حالته (جاهز / وضع الراحة).
/// يرسل طلب اكتشاف UDP إلى المنفذ 9302 على عنوان الجهاز.
final class PS5Discovery: ObservableObject {
    static let shared = PS5Discovery()

    struct Console: Equatable {
        var name: String
        var host: String
        var type: String
        var awake: Bool
        var mac: String
        /// اللعبة المشغّلة حاليًا (إن وجدت)
        var runningTitleID: String? = nil
        var runningAppName: String? = nil
        var ps5: Bool { type.uppercased().contains("PS5") }
        var statusText: String { awake ? "جاهز" : "وضع الراحة" }
    }

    @Published private(set) var console: Console?
    @Published private(set) var searching = false
    @Published private(set) var lastError: String?

    /// بحث يحدّث الواجهة.
    func probe(host raw: String) {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { lastError = "اكتب عنوان IP للجهاز"; return }
        AppSettings.shared.value.ps5Host = host
        searching = true
        lastError = nil
        Self.query(host: host) { [weak self] c in
            self?.searching = false
            if let c {
                self?.console = c
                PairedConsoles.shared.refreshHost(mac: c.mac, host: c.host)
            } else {
                self?.lastError = "لا يوجد رد. تأكد من العنوان، وأن الجهاز والآيفون على نفس الشبكة، وأن التشغيل عن بعد مفعّل."
            }
        }
    }

    /// استعلام واحد، والنتيجة على الخيط الرئيسي.
    static func query(host: String, timeout: TimeInterval = 2.5, completion: @escaping (Console?) -> Void) {
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 9302, using: .udp)
        var done = false
        func finish(_ c: Console?) {
            guard !done else { return }
            done = true
            conn.cancel()
            completion(c)
        }
        let request = "SRCH * HTTP/1.1\ndevice-discovery-protocol-version:00030010\n"
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: request.data(using: .utf8), completion: .contentProcessed { _ in })
                conn.receiveMessage { data, _, _, _ in
                    DispatchQueue.main.async {
                        if let data, let text = String(data: data, encoding: .utf8) {
                            finish(parse(text, host: host))
                        } else {
                            finish(nil)
                        }
                    }
                }
            case .failed:
                DispatchQueue.main.async { finish(nil) }
            default:
                break
            }
        }
        conn.start(queue: .global(qos: .userInitiated))
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }

    static func query(host: String, timeout: TimeInterval = 2.5) async -> Console? {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                query(host: host, timeout: timeout) { cont.resume(returning: $0) }
            }
        }
    }

    private static func parse(_ text: String, host: String) -> Console? {
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first, first.hasPrefix("HTTP") else { return nil }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 2 { fields[parts[0].lowercased()] = parts[1] }
        }
        return Console(name: fields["host-name"] ?? "PlayStation 5",
                       host: host,
                       type: fields["host-type"] ?? "PS5",
                       awake: first.contains("200"),
                       mac: fields["host-id"] ?? "",
                       runningTitleID: fields["running-app-titleid"],
                       runningAppName: fields["running-app-name"])
    }
}
