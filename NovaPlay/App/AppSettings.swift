import Foundation
import Combine
import CoreGraphics

/// مستطيل بنسب من صورة اللعبة (0…1)، الأصل أعلى اليسار.
struct NormRect: Codable, Equatable {
    var x: Double, y: Double, w: Double, h: Double

    static let bottom = NormRect(x: 0.05, y: 0.62, w: 0.9, h: 0.38)
    static let full = NormRect(x: 0, y: 0, w: 1, h: 1)

    var cg: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    /// يبقي المستطيل داخل الصورة وبحجم معقول.
    func clamped() -> NormRect {
        let cw = min(max(w, 0.08), 1), ch = min(max(h, 0.06), 1)
        return NormRect(x: min(max(x, 0), 1 - cw), y: min(max(y, 0), 1 - ch), w: cw, h: ch)
    }
}

/// نقطة بنسب من الشاشة (0…1)، الأصل أعلى اليسار.
struct NormPoint: Codable, Equatable {
    var x: Double, y: Double
}

/// كل إعدادات المستخدم، تُحفظ تلقائيًا.
struct NovaSettings: Codable, Equatable {
    // محرّك الذكاء الاصطناعي
    var upscale = true
    var frameGen = true
    var translate = true
    var dub = false

    // الصورة
    var sharpen: Double = 0.25
    var appleFrameGen = false        // توليد الفريمات بذكاء Apple (تجريبي، بيرجع للعادي إذا الجهاز ما لحّق)
    var appleUpscale = false         // ترقية 1080p لـ 4K بذكاء Apple (تجريبي، بيرجع لـ MetalFX إذا ما لحّق)
    // ألوان الصورة (PictureGrade): وضع جاهز من معايير المعايرة أو «مخصص»
    var picturePreset = "native"
    var picBrightness: Double = 0     // درجات تعريض (EV) −1…+1، 0 = كما هي
    var picContrast: Double = 1       // 0.7…1.4
    var picSaturation: Double = 1     // 0…2
    var picBlack: Double = 0          // −0.1…+0.1
    var picGamma: Double = 2.2        // غاما الشاشة: 2.2 غرفة مضيئة، 2.4 (BT.1886) غرفة مظلمة
    var picTemperature: Double = 6500 // كلفن، 6500 = D65
    var thermalAware = true
    var upscaleQuality = 1            // 0 = متوازنة (MetalFX لدقة الشاشة)، 1 = قصوى (ضعف الدقة ثم تنعيم)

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
    var ocrRegion = NormRect.bottom              // المنطقة التي تُقرأ منها الترجمة
    var subPhonePos = NormPoint(x: 0.5, y: 0.86) // مكان الترجمة على الآيفون
    var subGlassesPos = NormPoint(x: 0.5, y: 0.8)// مكان الترجمة داخل النظارة (من مساحة العين)
    var subCoverOriginal = false                 // (قديم) الفقاعة فوق النص الإنجليزي
    var subInPlace = true                        // الترجمة مكان النص الأصلي وبنفس ألوانه (بدل الفقاعة)
    var usePresetZones = true                    // مناطق القراءة الجاهزة لكل لعبة
    var translateScreenText = true               // ترجم باقي نصوص الشاشة (القوائم والتلميحات…) بدون دبلجة
    var colorNames = true                        // لوّن أسماء الشخصيات في الترجمة
    var subReadRate: Double = 30                 // كم مرة بالثانية تنقرأ منطقة الحوار (5…30)
    var subAppearDelay: Double = 0.1             // كم ثانية يثبت النص قبل ما تطلع ترجمته (0 = فوري)
    var subMinShow: Double = 1.2                 // أقل مدة تبقى فيها الترجمة على الشاشة
    var subHold: Double = 0.7                    // كم تبقى الترجمة بعد ما يختفي النص الأصلي
    var subFontScale: Double = 1.0
    var subBgOpacity: Double = 0.72
    var subShowOriginal = true
    var protectNames = true                      // لا تترجم أسماء الشخصيات
    var namesLatin = true                        // الأسماء تبقى بالإنجليزي متل ما هي بالترجمة (الكتابة العربية بس لنطق الدبلجة)
    var autoDetectNames = true                   // اكتشف الأسماء تلقائيًا من الحوارات
    var gameTextOn = true                        // استعمل نص اللعبة المستورد (إذا موجود) للترجمة الفورية
    var gameTextOnBattery = false                // كمّل الترجمة المسبقة الكاملة حتى بدون شاحن
    var dubVoiceID = ""
    var dubRate: Double = 0.52

    // مؤشر التصويب
    var crosshair = false
    var crosshairColor = 0
    var crosshairSize: Double = 22

    // البلايستيشن
    var ps5Host = ""
    var streamResolution = 1080      // 720 أو 1080 (أعلى دقة يبعتها البلايستيشن بالـ Remote Play)
    var streamFPS = 60               // 30 أو 60
    var streamBitrate = 40000        // كيلوبت/ثانية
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

extension NovaSettings {
    /// أعلى جودة: البلايستيشن يبعت حتى 1080p و60 فريم، والباقي ترقية على الآيفون.
    mutating func applyMaxQuality() {
        streamResolution = 1080
        streamFPS = 60
        streamHEVC = true
        streamBitrate = 40000
        upscale = true
        upscaleQuality = 1
    }

    var isMaxQuality: Bool {
        streamResolution == 1080 && streamFPS == 60 && streamHEVC && streamBitrate >= 40000 && upscale && upscaleQuality == 1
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
            let firstRunOfThisVersion = dict["upscaleQuality"] == nil
            // الإعداد القديم «من أسفل الشاشة فقط» = لا ← اقرأ كل الشاشة
            if dict["ocrRegion"] == nil, (dict["subtitleBottomOnly"] as? Bool) == false {
                dict["ocrRegion"] = ["x": 0.0, "y": 0.0, "w": 1.0, "h": 1.0]
            }
            for (k, v) in defaults where dict[k] == nil { dict[k] = v }
            if firstRunOfThisVersion {
                // أعلى جودة يقدر يبعتها الجهاز: 1080p و60 فريم بـ H.265 ومعدل عالي
                dict["streamResolution"] = 1080
                dict["streamFPS"] = 60
                dict["streamHEVC"] = true
                dict["streamBitrate"] = max(dict["streamBitrate"] as? Int ?? 0, 40000)
                dict["upscale"] = true
            }
            if let merged = try? JSONSerialization.data(withJSONObject: dict),
               let s = try? JSONDecoder().decode(NovaSettings.self, from: merged) {
                loaded = s
            }
        }
        snapshot = loaded
        value = loaded
    }
}
