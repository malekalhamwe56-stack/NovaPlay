import Foundation

/// ما يُرسم على النظارة بخطوة من خطوات المعايرة.
struct CAProbe: Equatable, CustomStringConvertible {
    var x: Double          // مكان الاختبار بنسبة من مساحة العين (العين اليسرى)
    var y: Double
    var axis: Int          // 0: إزاحة أفقية، 1: إزاحة عمودية
    var channel: Int       // 0 أحمر، 1 أزرق
    var offset: Double     // بكسل
    var description: String { "\(x),\(y),\(axis),\(channel),\(offset)" }
}

/// معايرة بطريقة «التطابق»: بكل نقطة اللاعب يزيح اللون لحتى يركب على الأخضر جوّا العدسة.
/// الإزاحة المقاسة = التصحيح المطلوب بهالنقطة. من كل النقاط نحسب أحسن قيم للنموذج:
///     الإزاحة = k · (r)^falloff · d     حيث d من مركز العدسة و r = |d| / نصف عرض العين
enum CACalibration {
    struct Zone: Hashable {
        var name: String
        var x: Double, y: Double
        var axis: Int
    }

    static let left = Zone(name: "الطرف اليسار", x: 0.06, y: 0.5, axis: 0)
    static let right = Zone(name: "الطرف اليمين", x: 0.94, y: 0.5, axis: 0)
    static let top = Zone(name: "فوق", x: 0.5, y: 0.08, axis: 1)
    static let bottom = Zone(name: "تحت", x: 0.5, y: 0.92, axis: 1)
    static let midLeft = Zone(name: "نص المسافة لليسار", x: 0.27, y: 0.5, axis: 0)

    static func zones(full: Bool) -> [Zone] {
        full ? [left, right, top, bottom, midLeft] : [left, right]
    }

    struct Step: Hashable {
        var zone: Zone
        var channel: Int       // 0 أحمر، 1 أزرق
    }

    static func steps(full: Bool) -> [Step] {
        zones(full: full).flatMap { z in [Step(zone: z, channel: 0), Step(zone: z, channel: 1)] }
    }

    struct Measurement {
        var step: Step
        var offset: Double     // بكسل على المحور
    }

    struct Params: Equatable {
        var red: Double        // caRed (%)
        var blue: Double       // caBlue (%)
        var falloff: Double
        var centerX: Double    // %
        var centerY: Double    // %
        var rms: Double = 0    // متوسط الخطأ المتبقي (بكسل)
    }

    /// الإزاحة المتوقعة (بكسل) بنقطة الخطوة من الإعدادات الحالية: نقطة بداية للاعب.
    static func predicted(_ step: Step, params p: Params, eye: CGSize) -> Double {
        let a = (step.channel == 0 ? p.red : p.blue) / 100
        return a * g(step, f: p.falloff, cx: p.centerX / 100, cy: p.centerY / 100, eye: eye)
    }

    /// الجزء من النموذج اللي ما بيعتمد على k (بكسل).
    private static func g(_ step: Step, f: Double, cx: Double, cy: Double, eye: CGSize) -> Double {
        let hx = Double(eye.width) / 2, hy = Double(eye.height) / 2
        let px = step.zone.x * Double(eye.width), py = step.zone.y * Double(eye.height)
        let dx = px - hx * (1 + cx), dy = py - hy * (1 + cy)
        let r = min((dx * dx + dy * dy).squareRoot() / hx, 1.6)
        let w = pow(r, f)
        return w * (step.zone.axis == 0 ? dx : dy)
    }

    /// أحسن قيم بأقل مربعات: k للأحمر والأزرق محلولة مباشرة، والمركز والتدرج بالبحث.
    static func fit(_ ms: [Measurement], eye: CGSize, current: Params) -> Params {
        let hasVertical = ms.contains { $0.step.zone.axis == 1 }
        let xs = Set(ms.map { $0.step.zone.x })
        let fitFalloff = xs.count >= 3
        let fGrid: [Double] = fitFalloff ? stride(from: 0.5, through: 3.0, by: 0.05).map { $0 } : [current.falloff]
        let cxGrid = stride(from: -0.15, through: 0.15, by: 0.0025).map { $0 }
        let cyGrid: [Double] = hasVertical ? stride(from: -0.15, through: 0.15, by: 0.005).map { $0 } : [current.centerY / 100]

        var best = current
        var bestErr = Double.infinity
        for f in fGrid {
            for cy in cyGrid {
                for cx in cxGrid {
                    var srR = 0.0, ssR = 0.0, srB = 0.0, ssB = 0.0
                    var gs = [Double](repeating: 0, count: ms.count)
                    for (i, m) in ms.enumerated() {
                        let gi = g(m.step, f: f, cx: cx, cy: cy, eye: eye)
                        gs[i] = gi
                        if m.step.channel == 0 { srR += m.offset * gi; ssR += gi * gi } else { srB += m.offset * gi; ssB += gi * gi }
                    }
                    let aR = ssR > 0 ? srR / ssR : current.red / 100
                    let aB = ssB > 0 ? srB / ssB : current.blue / 100
                    var err = 0.0
                    for (i, m) in ms.enumerated() {
                        let e = m.offset - (m.step.channel == 0 ? aR : aB) * gs[i]
                        err += e * e
                    }
                    // ميل خفيف لمركز العدسة بالنص لما القياسات ما بتفرّق
                    err += 2.0 * (cx * cx + cy * cy)
                    if err < bestErr {
                        bestErr = err
                        best = Params(red: aR * 100, blue: aB * 100, falloff: f, centerX: cx * 100, centerY: cy * 100)
                    }
                }
            }
        }
        best.rms = (max(bestErr, 0) / Double(max(ms.count, 1))).squareRoot()
        best.red = min(max(best.red, -2), 2)
        best.blue = min(max(best.blue, -2), 2)
        return best
    }
}
