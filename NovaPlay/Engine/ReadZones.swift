import SwiftUI
import CoreImage
import CoreVideo
import UIKit

// ───────────────────────────────────────────────────────────────
//  مناطق القراءة: كل نوع نص في اللعبة له منطقته (الحوار، سطر المهمة، التلميحات…).
//  لكل لعبة إعداد جاهز، ويقدر اللاعب يحركها ويغير حجمها ويحفظها للعبة أو للكل.
// ───────────────────────────────────────────────────────────────

enum ZoneKind: String, Codable, CaseIterable, Identifiable {
    case subtitles, objective, hints, messages, prompts, phone, map, screen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subtitles: return "الترجمة"
        case .objective: return "سطر المهمة"
        case .hints: return "المعلومات والتلميحات"
        case .messages: return "إشعارات الرسائل"
        case .prompts: return "تلميحات الأزرار"
        case .phone: return "الهاتف داخل اللعبة"
        case .map: return "الخريطة وGPS"
        case .screen: return "باقي الشاشة"
        }
    }

    var detail: String {
        switch self {
        case .subtitles: return "الحوارات. تُترجم وتُدبلج."
        case .objective: return "سطر المهمة الواحد تحت الترجمة (Drive to \"the studio\")."
        case .hints: return "مربع التلميحات أعلى اليسار، والإشعارات أعلى اليمين."
        case .messages: return "بطاقة الرسائل والمكالمات."
        case .prompts: return "نصوص الأزرار وخيارات الحوار."
        case .phone: return "الرسائل على الهاتف يلي بإيد الشخصية، بتظهر بلوحة على الجنب."
        case .map: return "مربع الاتجاهات وبطاقات الخريطة. أسماء الأماكن ما بتنترجم."
        case .screen: return "أي نص تاني على الشاشة، حتى اللافتات وكتابات السيارات. مطفى أساسًا."
        }
    }

    var icon: String {
        switch self {
        case .subtitles: return "captions.bubble.fill"
        case .objective: return "flag.fill"
        case .hints: return "info.circle.fill"
        case .messages: return "message.fill"
        case .prompts: return "gamecontroller.fill"
        case .phone: return "iphone"
        case .map: return "map.fill"
        case .screen: return "rectangle.dashed"
        }
    }

    var color: Color {
        switch self {
        case .subtitles: return Color(hex: 0x30D158)
        case .objective: return Color(hex: 0xF2C744)
        case .hints: return Color(hex: 0x409CFF)
        case .messages: return Color(hex: 0xBF5AF2)
        case .prompts: return Color(hex: 0xFF9F0A)
        case .phone: return Color(hex: 0xFF4F8B)
        case .map: return Color(hex: 0x5AD8E6)
        case .screen: return Color(hex: 0xAEAEB2)
        }
    }

    /// الدبلجة تنطق الحوار فقط.
    var spoken: Bool { self == .subtitles }

    /// كل كم ثانية تنقرا: الحوار بسرعة، والباقي أبطأ لتوفير المعالج.
    var interval: Double {
        switch self {
        case .subtitles: return 1.0 / 30   // الحوار له طابور وسرعة من الإعدادات (SubtitleTiming)
        case .screen: return 0.8
        default: return 0.5
        }
    }

    /// أصغر ارتفاع نص يُقرأ (نسبة من ارتفاع الصورة كاملة).
    var minTextHeight: Double { self == .subtitles ? 0.014 : 0.011 }
}

struct ReadZone: Codable, Equatable, Identifiable {
    var kind: ZoneKind
    var rects: [NormRect]
    var enabled: Bool
    var id: String { kind.rawValue }
}

struct ZoneLayout: Codable, Equatable {
    var zones: [ReadZone]

    func zone(_ k: ZoneKind) -> ReadZone? { zones.first { $0.kind == k } }

    func isOn(_ k: ZoneKind) -> Bool { zone(k)?.enabled ?? false }

    /// يضمن وجود كل الأنواع وبترتيب ثابت (لإعدادات محفوظة قبل إضافة نوع جديد).
    func normalized() -> ZoneLayout {
        let generic = ZoneLayout.generic
        return ZoneLayout(zones: ZoneKind.allCases.map { k in
            if var z = zone(k) {
                z.rects = z.rects.map { $0.clampedLoose() }
                if z.rects.isEmpty { z.rects = generic.zone(k)?.rects ?? [.full] }
                if k == .subtitles { z.enabled = true }
                return z
            }
            return generic.zone(k) ?? ReadZone(kind: k, rects: [.full], enabled: false)
        })
    }

    /// المناطق الأساسية لأي لعبة: الحوار أسفل المنتصف، والباقي بأماكنها المعتادة.
    static let generic = ZoneLayout(zones: [
        ReadZone(kind: .subtitles, rects: [NormRect(x: 0.14, y: 0.72, w: 0.72, h: 0.21)], enabled: true),
        ReadZone(kind: .objective, rects: [NormRect(x: 0.22, y: 0.93, w: 0.56, h: 0.065)], enabled: true),
        ReadZone(kind: .hints, rects: [NormRect(x: 0.01, y: 0.03, w: 0.3, h: 0.26),
                                       NormRect(x: 0.7, y: 0.03, w: 0.29, h: 0.22)], enabled: true),
        ReadZone(kind: .messages, rects: [NormRect(x: 0.74, y: 0.55, w: 0.25, h: 0.2)], enabled: true),
        ReadZone(kind: .prompts, rects: [NormRect(x: 0.74, y: 0.78, w: 0.25, h: 0.2)], enabled: true),
        ReadZone(kind: .phone, rects: [NormRect(x: 0.58, y: 0.2, w: 0.3, h: 0.62)], enabled: false),
        ReadZone(kind: .map, rects: [NormRect(x: 0.01, y: 0.7, w: 0.21, h: 0.28)], enabled: true),
        // باقي الشاشة مطفى أساسًا: بيقرا لافتات الشوارع ولوحات السيارات وكتابات العالم
        ReadZone(kind: .screen, rects: [.full], enabled: false),
    ])

    /// «عام»: بدون لعبة معروفة.
    static let general = generic
}

extension NormRect {
    /// مثل clamped لكن يسمح بمناطق أصغر (سطر مهمة رفيع، زر صغير).
    func clampedLoose() -> NormRect {
        let cw = min(max(w, 0.04), 1), ch = min(max(h, 0.03), 1)
        return NormRect(x: min(max(x, 0), 1 - cw), y: min(max(y, 0), 1 - ch), w: cw, h: ch)
    }

    func contains(_ p: CGPoint) -> Bool {
        Double(p.x) >= x && Double(p.x) <= x + w && Double(p.y) >= y && Double(p.y) <= y + h
    }
}

// MARK: - إعدادات جاهزة لألعاب معروفة

struct GamePreset: Identifiable {
    let id: String
    let title: String
    /// كلمات تميز اسم اللعبة كما يرسله الجهاز (بحروف صغيرة).
    let match: [String]
    let layout: ZoneLayout
    /// وين تفعّل أسماء المتحدثين داخل اللعبة (تساعد الدبلجة والأسماء).
    let speakerTip: String?

    static func find(name: String?) -> GamePreset? {
        guard let n = name?.lowercased(), !n.isEmpty else { return nil }
        let folded = n.folding(options: [.diacriticInsensitive], locale: nil)
        return all.first { p in p.match.contains { folded.contains($0) } }
    }

    static func byID(_ id: String?) -> GamePreset? { all.first { $0.id == id } }

    private static func makeLayout(sub: NormRect, objective: NormRect? = nil, hints: [NormRect]? = nil,
                               messages: NormRect? = nil, prompts: NormRect? = nil,
                               phone: NormRect? = nil, map: NormRect? = nil) -> ZoneLayout {
        var l = ZoneLayout.generic
        func set(_ k: ZoneKind, _ rects: [NormRect]?) {
            guard let rects, let i = l.zones.firstIndex(where: { $0.kind == k }) else { return }
            l.zones[i].rects = rects
            l.zones[i].enabled = true
        }
        set(.subtitles, [sub])
        set(.objective, objective.map { [$0] })
        set(.hints, hints)
        set(.messages, messages.map { [$0] })
        set(.prompts, prompts.map { [$0] })
        set(.phone, phone.map { [$0] })
        set(.map, map.map { [$0] })
        return l
    }

    static let all: [GamePreset] = [
        GamePreset(id: "gta6", title: "Grand Theft Auto VI",
                   match: ["grand theft auto vi", "gta vi", "gta 6", "gta6"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.7, w: 0.7, h: 0.23),
                                  objective: NormRect(x: 0.2, y: 0.93, w: 0.6, h: 0.06),
                                  hints: [NormRect(x: 0.005, y: 0.2, w: 0.27, h: 0.25),
                                          NormRect(x: 0.76, y: 0.2, w: 0.235, h: 0.28)],
                                  messages: NormRect(x: 0.78, y: 0.6, w: 0.215, h: 0.2),
                                  prompts: NormRect(x: 0.78, y: 0.8, w: 0.215, h: 0.18),
                                  phone: NormRect(x: 0.6, y: 0.22, w: 0.28, h: 0.62),
                                  map: NormRect(x: 0.005, y: 0.72, w: 0.2, h: 0.26)),
                   speakerTip: "Settings › UI › Subtitles & Captions › Speaker Names"),
        GamePreset(id: "gta5", title: "Grand Theft Auto V",
                   match: ["grand theft auto v", "gta v", "gta 5", "gta5"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.8, w: 0.7, h: 0.16),
                                  objective: NormRect(x: 0.15, y: 0.8, w: 0.7, h: 0.16),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.32, h: 0.22)],
                                  messages: NormRect(x: 0.01, y: 0.4, w: 0.28, h: 0.22),
                                  prompts: NormRect(x: 0.72, y: 0.82, w: 0.27, h: 0.16),
                                  phone: NormRect(x: 0.66, y: 0.35, w: 0.25, h: 0.6),
                                  map: NormRect(x: 0.01, y: 0.74, w: 0.2, h: 0.24)),
                   speakerTip: nil),
        GamePreset(id: "rdr2", title: "Red Dead Redemption 2",
                   match: ["red dead redemption 2", "red dead redemption ii", "rdr2"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.76, w: 0.7, h: 0.18),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.32, h: 0.24)],
                                  prompts: NormRect(x: 0.7, y: 0.78, w: 0.29, h: 0.2),
                                  map: NormRect(x: 0.01, y: 0.72, w: 0.2, h: 0.26)),
                   speakerTip: nil),
        GamePreset(id: "gow", title: "God of War",
                   match: ["god of war"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.74, w: 0.7, h: 0.2),
                                  objective: NormRect(x: 0.3, y: 0.02, w: 0.4, h: 0.08),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.3, h: 0.2)],
                                  prompts: NormRect(x: 0.72, y: 0.8, w: 0.27, h: 0.18)),
                   speakerTip: "Settings › Accessibility › Subtitles › Speaker Name"),
        GamePreset(id: "tlou", title: "The Last of Us",
                   match: ["the last of us"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.74, w: 0.7, h: 0.2),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.3, h: 0.2)],
                                  prompts: NormRect(x: 0.35, y: 0.6, w: 0.3, h: 0.12)),
                   speakerTip: "Options › Accessibility › Subtitles › Show Speaker Names"),
        GamePreset(id: "spiderman", title: "Marvel's Spider-Man",
                   match: ["spider-man", "spiderman"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.76, w: 0.7, h: 0.18),
                                  objective: NormRect(x: 0.7, y: 0.03, w: 0.29, h: 0.12),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.3, h: 0.2)],
                                  phone: NormRect(x: 0.66, y: 0.15, w: 0.33, h: 0.4)),
                   speakerTip: nil),
        GamePreset(id: "ghost", title: "Ghost of Tsushima",
                   match: ["ghost of tsushima", "ghost of yotei", "ghost of yōtei"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.76, w: 0.7, h: 0.18),
                                  objective: NormRect(x: 0.72, y: 0.03, w: 0.27, h: 0.12),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.3, h: 0.2)]),
                   speakerTip: nil),
        GamePreset(id: "ac", title: "Assassin's Creed",
                   match: ["assassin's creed", "assassins creed"],
                   layout: makeLayout(sub: NormRect(x: 0.15, y: 0.76, w: 0.7, h: 0.18),
                                  objective: NormRect(x: 0.72, y: 0.03, w: 0.27, h: 0.16),
                                  hints: [NormRect(x: 0.01, y: 0.02, w: 0.3, h: 0.2)],
                                  prompts: NormRect(x: 0.72, y: 0.82, w: 0.27, h: 0.16)),
                   speakerTip: nil),
    ]
}

// MARK: - المخزن: الإعداد الفعّال الآن، والمحفوظ لكل لعبة

final class ZoneStore: ObservableObject {
    static let shared = ZoneStore()

    enum Target: Hashable { case game, general }

    @Published private(set) var gameKey: String?
    @Published private(set) var gameName: String?
    /// لعبة اختارها اللاعب من القائمة إذا ما انعرفت اللعبة تلقائيًا (عبر PSN مثلًا).
    @Published var chosenPresetID: String? {
        didSet { save(); refresh(); TranslationMemory.shared.setGame(layoutKey) }
    }
    @Published private(set) var custom: [String: ZoneLayout] = [:]
    @Published private(set) var general: ZoneLayout = .general
    @Published private(set) var lastFrame: UIImage?

    private let storeKey = "nova.zones.v1"
    private let lock = NSLock()
    private var snapGame: ZoneLayout = .generic
    private var snapGeneral: ZoneLayout = .general
    private var snapHasGame = false
    private var snapKey: String?

    private struct Stored: Codable {
        var custom: [String: ZoneLayout]
        var general: ZoneLayout
        var chosen: String?
        var lastKey: String?
        var lastName: String?
        var screenOff: Bool? = nil   // مرة وحدة: «باقي الشاشة» صار مطفى أساسًا
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: storeKey),
           let s = try? JSONDecoder().decode(Stored.self, from: data) {
            custom = s.custom.mapValues { $0.normalized() }
            general = s.general.normalized()
            if s.screenOff != true {
                custom = custom.mapValues { Self.withoutScreen($0) }
                general = Self.withoutScreen(general)
                needsMigrationSave = true
            }
            chosenPresetID = s.chosen
            // آخر لعبة انلعبت: لتقدر تعدّل مناطقها من الإعدادات بدون ما تكون عم تلعب
            gameKey = s.lastKey
            gameName = s.lastName
        } else {
            // منطقة الحوار القديمة إن كانت مخصصة (مش كل الشاشة) تصير منطقة الترجمة
            var g = ZoneLayout.general
            let old = AppSettings.shared.current.ocrRegion
            if old.h < 0.6, let i = g.zones.firstIndex(where: { $0.kind == .subtitles }) {
                g.zones[i].rects = [old]
            }
            general = g
        }
        lastFrame = gameKey.flatMap { Self.loadFrame(key: $0) } ?? Self.loadFrame(key: "last")
        refresh()
        if needsMigrationSave { save() }
    }

    private var needsMigrationSave = false

    private static func withoutScreen(_ l: ZoneLayout) -> ZoneLayout {
        var l = l
        if let i = l.zones.firstIndex(where: { $0.kind == .screen }) { l.zones[i].enabled = false }
        return l
    }

    // MARK: اللعبة

    func setGame(id: String?, name: String?) {
        let clean = id?.trimmingCharacters(in: .whitespaces)
        let key = (clean?.isEmpty == false) ? clean : (name?.isEmpty == false ? name!.lowercased() : nil)
        guard key != gameKey || name != gameName else { return }
        gameKey = key
        gameName = name
        if let key, let img = Self.loadFrame(key: key) { lastFrame = img }
        save()
        refresh()
        TranslationMemory.shared.setGame(layoutKey)
    }

    /// جلسة جديدة: اللعبة غير معروفة لحد ما يجاوب الجهاز (إلا إذا اختارها اللاعب).
    func sessionStarted() {
        gameKey = nil
        gameName = nil
        refresh()
        TranslationMemory.shared.setGame(layoutKey)
    }

    /// الإعداد الجاهز للعبة الحالية (من اسمها، أو من اختيار اللاعب).
    var preset: GamePreset? { GamePreset.find(name: gameName) ?? GamePreset.byID(chosenPresetID) }

    var hasGame: Bool { gameKey != nil || chosenPresetID != nil }

    var gameTitle: String { gameName ?? preset?.title ?? "اللعبة" }

    /// مفتاح حفظ تعديلات اللاعب للعبة الحالية.
    private var layoutKey: String? { gameKey ?? chosenPresetID.map { "preset:" + $0 } }

    var hasCustom: Bool { layoutKey.map { custom[$0] != nil } ?? false }

    // MARK: الإعداد

    func layout(for target: Target) -> ZoneLayout {
        switch target {
        case .general: return general
        case .game:
            if let k = layoutKey, let c = custom[k] { return c }
            return preset?.layout ?? .generic
        }
    }

    func save(_ layout: ZoneLayout, for target: Target) {
        let l = layout.normalized()
        switch target {
        case .general: general = l
        case .game:
            guard let k = layoutKey else { general = l; break }
            custom[k] = l
        }
        save()
        refresh()
    }

    func resetGame() {
        if let k = layoutKey { custom[k] = nil }
        save()
        refresh()
    }

    /// الإعداد المستخدم الآن في القراءة (آمن من أي خيط).
    var active: ZoneLayout {
        let usePresets = AppSettings.shared.current.usePresetZones
        lock.lock(); defer { lock.unlock() }
        return snapHasGame && usePresets ? snapGame : snapGeneral
    }

    /// الهدف الذي يُقرأ منه الآن.
    var activeTarget: Target {
        hasGame && AppSettings.shared.current.usePresetZones ? .game : .general
    }

    func refresh() {
        let g = layout(for: .game), gen = general, has = hasGame, key = gameKey
        lock.lock()
        snapGame = g; snapGeneral = gen; snapHasGame = has; snapKey = key
        lock.unlock()
    }

    private func save() {
        let s = Stored(custom: custom, general: general, chosen: chosenPresetID, lastKey: gameKey, lastName: gameName,
                       screenOff: true)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: storeKey) }
    }

    // MARK: آخر صورة من البلايستيشن (خلفية شاشة المناطق)

    private static var framesDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("frames")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func fileName(_ key: String) -> String {
        let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return String(safe.prefix(60)) + ".jpg"
    }

    private static func loadFrame(key: String) -> UIImage? {
        UIImage(contentsOfFile: framesDir.appendingPathComponent(fileName(key)).path)
    }

    private static let ci = CIContext(options: [.cacheIntermediates: false])

    /// يحفظ صورة من البث (يُستدعى على خيط خلفي).
    func storeFrame(_ pb: CVPixelBuffer) {
        let image = CIImage(cvPixelBuffer: pb)
        let scale = 960 / max(image.extent.width, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = Self.ci.createCGImage(small, from: small.extent) else { return }
        let ui = UIImage(cgImage: cg)
        if let data = ui.jpegData(compressionQuality: 0.8) {
            try? data.write(to: Self.framesDir.appendingPathComponent(Self.fileName("last")))
            lock.lock(); let key = snapKey; lock.unlock()
            if let key { try? data.write(to: Self.framesDir.appendingPathComponent(Self.fileName(key))) }
        }
        DispatchQueue.main.async { self.lastFrame = ui }
    }
}
