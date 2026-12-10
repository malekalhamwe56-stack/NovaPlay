import Foundation

/// ألوان الصورة: أوضاع جاهزة مأخوذة من معايير معايرة الشاشات، وتحكم يدوي بنفس ترتيب إعدادات التلفزيونات.
///
/// المصادر:
/// - Filmmaker Mode (UHD Alliance): أبيض D65، بدون حدة ولا تنعيم حركة ولا معالجة إضافية.
/// - ITU-R BT.1886: غاما 2.4، معيار الفيديو للمشاهدة بغرفة معتمة.
/// - ISF Day / ISF Night: وضع للغرفة المضيئة ووضع للغرفة المعتمة.
/// - RTINGS: غاما 2.2 للغرف المضيئة، و2.4 (BT.1886) للغرفة المظلمة.
/// - وضع Vivid بأجهزة العرض: ألوان أقوى للألعاب (مش معيار معايرة).
///
/// صورة البلايستيشن مرمّزة لـ BT.709 / BT.1886 (غاما 2.4)، وشاشة الآيفون بتعرض بغاما sRGB (~2.2):
/// فغاما 2.4 هون = نرفع القيم للأس 2.4÷2.2.
enum PictureGrade {
    struct Preset: Identifiable {
        let id: String
        let title: String
        let source: String
        let detail: String
        var brightness = 0.0, contrast = 1.0, saturation = 1.0, black = 0.0, gamma = 2.2, temperature = 6500.0
        var sharpen: Double? = nil       // nil = يضل متل ما هو
        var frameGen: Bool? = nil
    }

    static let presets: [Preset] = [
        Preset(id: "native", title: "الأصلي", source: "بدون تعديل",
               detail: "الصورة متل ما بيبعتها البلايستيشن تمامًا."),
        Preset(id: "filmmaker", title: "Filmmaker Mode", source: "UHD Alliance",
               detail: "أبيض D65، بدون حدة ولا توليد فريمات ولا أي تحسين، وغاما 2.4 (BT.1886). متل ما صممها صانعو اللعبة. للغرفة المعتمة.",
               gamma: 2.4, sharpen: 0, frameGen: false),
        Preset(id: "isfDay", title: "غرفة مضيئة", source: "ISF Day · RTINGS",
               detail: "أبيض D65 وغاما 2.2 للنهار والإضاءة القوية، بدون حدة مصطنعة.",
               gamma: 2.2, sharpen: 0),
        Preset(id: "isfNight", title: "غرفة مظلمة", source: "ISF Night · ITU-R BT.1886",
               detail: "أبيض D65 وغاما 2.4: أسود أعمق وتباين متل الصالة. أحسن شي بالنظارة وبالليل.",
               gamma: 2.4, sharpen: 0),
        Preset(id: "vivid", title: "حيوي للألعاب", source: "وضع Vivid بالشاشات",
               detail: "ألوان أقوى وتباين وسطوع أعلى. مش دقيق متل الباقي، بس بيبين قوي بالنهار.",
               brightness: 0.15, contrast: 1.1, saturation: 1.2),
    ]

    static func preset(_ id: String) -> Preset? { presets.first { $0.id == id } }

    /// يطبّق وضع جاهز على الإعدادات (ومعه الحدة وتوليد الفريمات إذا الوضع بيحددهم).
    static func choose(_ p: Preset, in s: inout NovaSettings) {
        s.picturePreset = p.id
        s.picBrightness = p.brightness
        s.picContrast = p.contrast
        s.picSaturation = p.saturation
        s.picBlack = p.black
        s.picGamma = p.gamma
        s.picTemperature = p.temperature
        if let v = p.sharpen { s.sharpen = v }
        if let v = p.frameGen { s.frameGen = v }
    }

    static func isNeutral(_ s: NovaSettings) -> Bool {
        abs(s.picBrightness) < 0.005 && abs(s.picContrast - 1) < 0.005 && abs(s.picSaturation - 1) < 0.005
            && abs(s.picBlack) < 0.002 && abs(s.picGamma - 2.2) < 0.005 && abs(s.picTemperature - 6500) < 25
    }

    static func key(_ s: NovaSettings) -> String {
        "\(s.picBrightness)|\(s.picContrast)|\(s.picSaturation)|\(s.picBlack)|\(s.picGamma)|\(s.picTemperature)"
    }

    static func apply(_ s: NovaSettings, to p: inout FinalParams) {
        guard !isNeutral(s) else { p.grade = 0; return }
        p.grade = 1
        p.exposure = Float(pow(2.0, min(max(s.picBrightness, -1), 1)))
        p.contrast = Float(min(max(s.picContrast, 0.5), 1.6))
        p.saturation = Float(min(max(s.picSaturation, 0), 2))
        p.black = Float(min(max(s.picBlack, -0.15), 0.15))
        p.gammaExp = Float(min(max(s.picGamma, 1.6), 2.8) / 2.2)
        let wb = whiteBalance(kelvin: s.picTemperature)
        p.wbR = wb.0; p.wbG = wb.1; p.wbB = wb.2
    }

    /// مضاعفات القنوات (ضوء خطي) لتحويل أبيض D65 إلى حرارة لون ثانية، بنفس الإضاءة.
    /// لون الجسم الأسود بتقريب Tanner Helland، منسوبًا لـ 6500K.
    static func whiteBalance(kelvin: Double) -> (Float, Float, Float) {
        func rgb(_ k: Double) -> (Double, Double, Double) {
            let t = min(max(k, 1000), 40000) / 100
            let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
            let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
            let b = t >= 66 ? 255 : (t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307)
            func lin(_ v: Double) -> Double { pow(min(max(v, 1), 255) / 255, 2.2) }
            return (lin(r), lin(g), lin(b))
        }
        let ref = rgb(6500), cur = rgb(kelvin)
        var r = cur.0 / ref.0, g = cur.1 / ref.1, b = cur.2 / ref.2
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r /= y; g /= y; b /= y
        return (Float(r), Float(g), Float(b))
    }
}
