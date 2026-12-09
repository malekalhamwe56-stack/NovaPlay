import Foundation
import Combine

/// كل إعدادات المستخدم، تُحفظ تلقائيًا.
struct NovaSettings: Codable, Equatable {
    // محرّك الذكاء الاصطناعي
    var upscale = true
    var frameGen = true
    var translate = true
    var dub = false

    // الصورة
    var sharpen: Double = 0.25
    var thermalAware = true

    // نظارات XR: تصحيح الانحراف اللوني الجانبي.
    // caRed/caBlue: كم نكبّر (+) أو نصغّر (−) القناة عند الحافة الأفقية للعدسة، كنسبة مئوية.
    // العدسة تصغّر الأحمر وتكبّر الأزرق، فالقيم الصحيحة عادة: أحمر موجب وأزرق سالب.
    var caEnabled = true
    var caRed: Double = 0
    var caBlue: Double = 0
    var caFalloff: Double = 1.5      // الإزاحة تكبر مثل r^(1+falloff): 1.5 من تحليل صور Beast XR
    var caCenterX: Double = 0        // مركز العدسة: إزاحة أفقية % من نصف العرض (تنعكس للعين اليمنى بوضع 3D)
    var caCenterY: Double = 0        // إزاحة عمودية % من نصف الارتفاع
    var screenInches = 150
    var subtitlesOnGlasses = true

    // الترجمة والدبلجة
    var subtitleBottomOnly = true
    var dubVoiceID = ""
    var dubRate: Double = 0.52

    // مؤشر التصويب
    var crosshair = false
    var crosshairColor = 0
    var crosshairSize: Double = 22

    // البلايستيشن
    var ps5Host = ""
    var streamResolution = 1080      // 720 أو 1080
    var streamFPS = 60               // 30 أو 60
    var streamBitrate = 15000        // كيلوبت/ثانية
    var streamHEVC = true            // H.265: جودة أعلى بنفس السرعة

    // اللعب من خارج البيت (عبر الإنترنت)
    var remoteAutoFallback = true    // إذا لم يوجد الجهاز على الشبكة المحلية جرّب العنوان الخارجي
    var remoteForce = false          // اختبار: استخدم العنوان الخارجي دائمًا حتى داخل البيت
    var remoteResolution = 720
    var remoteFPS = 60
    var remoteBitrate = 8000
    var psnFallback = true           // إذا لم ينجح غيره: الاتصال عبر خوادم PlayStation (بدون إعداد الراوتر)

    // الدردشة الصوتية
    var micAutoOn = false            // تشغيل المايك تلقائيًا عند بدء اللعب

    // ملف إعدادات لكل لعبة
    var gameProfiles = true

    // الشاشة الخارجية: 0 = نظارة XR (تصحيح لوني)، 1 = تلفزيون / AirPlay
    var externalMode = 0
    var tvOverscan: Double = 0       // 0…0.08 تصغير الصورة للتلفزيونات التي تقص الأطراف

    // الاهتزاز والأزرار التكيفية
    var hapticsEnabled = true
    var hapticsStrength: Double = 1.0     // 0…1.5
    var phoneRumble = false               // اهتزاز الآيفون إن لم توجد يد تدعم الاهتزاز
    var adaptiveTriggers = true
    var triggerStrength: Double = 1.0     // 0…1

    /// نسبة حجم الصورة داخل شاشة النظارة حسب الحجم الافتراضي المختار.
    var screenScale: Double {
        switch screenInches {
        case 80: return 0.55
        case 120: return 0.75
        case 150: return 0.88
        default: return 1.0
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private static let key = "nova.settings.v1"

    private let lock = NSLock()
    private var snapshot: NovaSettings

    @Published var value: NovaSettings {
        didSet {
            lock.lock(); snapshot = value; lock.unlock()
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    /// قراءة آمنة من أي خيط (يستخدمها محرّك الرسم وخيوط الفيديو).
    var current: NovaSettings {
        lock.lock(); defer { lock.unlock() }
        return snapshot
    }

    private init() {
        var loaded = NovaSettings()
        if let data = UserDefaults.standard.data(forKey: Self.key),
           var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(NovaSettings())) as? [String: Any] {
            // نكمل أي مفتاح جديد بقيمته الافتراضية حتى لا تضيع الإعدادات بعد التحديث
            for (k, v) in defaults where dict[k] == nil { dict[k] = v }
            if let merged = try? JSONSerialization.data(withJSONObject: dict),
               let s = try? JSONDecoder().decode(NovaSettings.self, from: merged) {
                loaded = s
            }
        }
        snapshot = loaded
        value = loaded
    }
}
