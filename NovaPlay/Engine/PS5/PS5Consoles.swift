import Foundation
import Security

/// جهاز تم ربطه بالتطبيق (يتم مرة واحدة برمز من الجهاز).
struct PairedConsole: Codable, Identifiable, Equatable {
    var id = UUID()
    var host: String
    var nickname: String
    var registKey: String      // 16 حرفًا
    var rpKey: Data            // 16 بايت
    var accountID: Data        // 8 بايت
    var ps5: Bool
    var mac: String
    /// عنوان خارجي للعب من خارج البيت: IP عام أو اسم DDNS (مثل myps5.duckdns.org) مع فتح المنافذ في الراوتر.
    var remoteHost: String? = nil
    /// معرّف الجهاز في حساب PSN (hex) للعب عبر خوادم سوني بدون إعداد الراوتر.
    var duid: String? = nil

    /// جهاز أضيف من حساب PSN فقط (بدون ربط محلي): يتصل دائمًا عبر الإنترنت.
    var psnOnly: Bool { host.isEmpty }
    var canUsePSN: Bool { duid != nil }
}

/// يحفظ الأجهزة المربوطة في سلسلة المفاتيح (Keychain) لأن فيها مفاتيح الاتصال.
final class PairedConsoles: ObservableObject {
    static let shared = PairedConsoles()

    @Published private(set) var list: [PairedConsole] = []

    private init() { list = Self.load() }

    func add(_ c: PairedConsole) {
        // يحافظ على معرّف PSN إن كان الجهاز معروفًا من الحساب بنفس الاسم
        let psn = list.first { $0.psnOnly && $0.nickname == c.nickname }
        list.removeAll { !$0.psnOnly && ($0.mac == c.mac || $0.host == c.host) }
        list.removeAll { $0.id == psn?.id }
        var c = c
        if c.duid == nil { c.duid = psn?.duid }
        list.insert(c, at: 0)
        save()
    }

    func remove(_ c: PairedConsole) {
        list.removeAll { $0.id == c.id }
        save()
    }

    /// MAC normalized for comparing ("AA:BB:..." from pairing vs "AABB..." from discovery).
    static func macKey(_ mac: String) -> String { mac.uppercased().filter(\.isHexDigit) }

    /// The paired console with this MAC, if any.
    func paired(mac: String) -> PairedConsole? {
        let key = Self.macKey(mac)
        guard !key.isEmpty else { return nil }
        return list.first { !$0.psnOnly && Self.macKey($0.mac) == key }
    }

    /// إذا وُجد جهاز مربوط بعنوان جديد (تغيّرت الشبكة أو أعطاه الراوتر عنوانًا آخر) يحدّث عنوانه.
    func refreshHost(mac: String, host: String) {
        guard let c = paired(mac: mac), c.host != host else { return }
        updateHost(c, host: host)
    }

    func updateHost(_ c: PairedConsole, host: String) {
        guard let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        list[i].host = host
        save()
    }

    /// يضيف أو يحدّث جهازًا من حساب PSN. إذا كان مربوطًا محليًا بنفس الاسم، يُضاف له معرّف PSN فقط.
    func upsertPSN(name: String, duid: String, ps5: Bool, accountID: Data) {
        if let i = list.firstIndex(where: { $0.duid == duid }) {
            list[i].nickname = list[i].nickname.isEmpty ? name : list[i].nickname
        } else if let i = list.firstIndex(where: { !$0.psnOnly && $0.nickname == name && $0.duid == nil }) {
            list[i].duid = duid
        } else {
            list.append(PairedConsole(host: "", nickname: name, registKey: "", rpKey: Data(), accountID: accountID,
                                      ps5: ps5, mac: "", remoteHost: nil, duid: duid))
        }
        save()
    }

    func updateRemoteHost(_ c: PairedConsole, remote: String) {
        guard let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        let t = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        list[i].remoteHost = t.isEmpty ? nil : t
        save()
    }

    /// يُحفظ في سلسلة المفاتيح المشتركة حتى يقرأه الودجت و Siri (إيقاظ الجهاز).
    private func save() {
        guard let data = try? JSONEncoder().encode(list) else { return }
        SharedStore.saveData(data)
    }

    private static func load() -> [PairedConsole] {
        guard let data = SharedStore.loadData(),
              let list = try? JSONDecoder().decode([PairedConsole].self, from: data) else { return [] }
        return list
    }
}

/// رقم حساب PSN: يقبل الصيغة Base64 (مثل chiaki) أو الرقم العشري.
enum PSNAccountID {
    static func parse(_ raw: String) -> Data? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = UInt64(s) {
            var le = n.littleEndian
            return Data(bytes: &le, count: 8)
        }
        if let d = Data(base64Encoded: s), d.count == 8 { return d }
        return nil
    }
}
