import Foundation

/// إعدادات محفوظة لكل لعبة: يتعرف التطبيق على اللعبة المشغّلة على الجهاز ويطبق إعداداتها تلقائيًا.
/// عند تغيير اللعبة تُحفظ إعدادات اللعبة السابقة كما تركتها، وتُحمَّل إعدادات الجديدة إن وجدت.
final class GameProfiles: ObservableObject {
    static let shared = GameProfiles()

    /// الإعدادات التي تتغير من لعبة لأخرى (جودة البث تبقى عامة لأنها تُحدد قبل الاتصال).
    struct Profile: Codable, Equatable {
        var name: String
        var upscale: Bool
        var frameGen: Bool
        var sharpen: Double
        var translate: Bool
        var dub: Bool
        var crosshair: Bool
        var crosshairColor: Int
        var crosshairSize: Double
        var hapticsStrength: Double
        var triggerStrength: Double
        // أماكن الترجمة لكل لعبة (اختيارية حتى تنقرأ الملفات القديمة)
        var ocrRegion: NormRect?
        var subPhonePos: NormPoint?
        var subGlassesPos: NormPoint?
        var subCoverOriginal: Bool?

        init(name: String, from s: NovaSettings) {
            self.name = name
            upscale = s.upscale; frameGen = s.frameGen; sharpen = s.sharpen
            translate = s.translate; dub = s.dub
            crosshair = s.crosshair; crosshairColor = s.crosshairColor; crosshairSize = s.crosshairSize
            hapticsStrength = s.hapticsStrength; triggerStrength = s.triggerStrength
            ocrRegion = s.ocrRegion; subPhonePos = s.subPhonePos; subGlassesPos = s.subGlassesPos
            subCoverOriginal = s.subCoverOriginal
        }

        func apply(to s: inout NovaSettings) {
            s.upscale = upscale; s.frameGen = frameGen; s.sharpen = sharpen
            s.translate = translate; s.dub = dub
            s.crosshair = crosshair; s.crosshairColor = crosshairColor; s.crosshairSize = crosshairSize
            s.hapticsStrength = hapticsStrength; s.triggerStrength = triggerStrength
            if let ocrRegion { s.ocrRegion = ocrRegion }
            if let subPhonePos { s.subPhonePos = subPhonePos }
            if let subGlassesPos { s.subGlassesPos = subGlassesPos }
            if let subCoverOriginal { s.subCoverOriginal = subCoverOriginal }
        }
    }

    @Published private(set) var profiles: [String: Profile] = [:]
    @Published private(set) var currentTitleID: String?
    @Published var lastApplied: String?

    private let key = "nova.gameProfiles"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let p = try? JSONDecoder().decode([String: Profile].self, from: data) {
            profiles = p
        }
    }

    /// تُستدعى عند كل استعلام للجهاز أثناء اللعب.
    func gameDetected(titleID: String, name: String?) {
        guard AppSettings.shared.current.gameProfiles else { return }
        let id = titleID.trimmingCharacters(in: .whitespaces)
        guard id != (currentTitleID ?? "") else { return }
        // احفظ إعدادات اللعبة السابقة كما تركها اللاعب
        if let old = currentTitleID, !old.isEmpty {
            profiles[old] = Profile(name: profiles[old]?.name ?? old, from: AppSettings.shared.value)
        }
        currentTitleID = id
        guard !id.isEmpty else { save(); return }   // الشاشة الرئيسية للجهاز
        if let p = profiles[id] {
            var s = AppSettings.shared.value
            p.apply(to: &s)
            AppSettings.shared.value = s
            lastApplied = "طُبّقت إعدادات \(p.name)"
        } else {
            profiles[id] = Profile(name: name ?? id, from: AppSettings.shared.value)
            lastApplied = "ملف جديد لـ \(name ?? id)"
        }
        save()
    }

    /// يحفظ إعدادات اللعبة الحالية فورًا (زر «احفظ لهذه اللعبة»).
    func saveCurrent() {
        guard let id = currentTitleID, !id.isEmpty else { return }
        profiles[id] = Profile(name: profiles[id]?.name ?? id, from: AppSettings.shared.value)
        save()
        lastApplied = "حُفظت إعدادات \(profiles[id]?.name ?? id)"
    }

    func sessionEnded() {
        DispatchQueue.main.async {
            if let id = self.currentTitleID, !id.isEmpty {
                self.profiles[id] = Profile(name: self.profiles[id]?.name ?? id, from: AppSettings.shared.value)
                self.save()
            }
            self.currentTitleID = nil
        }
    }

    func delete(_ id: String) {
        profiles[id] = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: key) }
    }
}
