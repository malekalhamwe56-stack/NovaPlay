import Foundation
import CoreHaptics
import GameController

/// ينقل اهتزاز اللعبة من البلايستيشن إلى يد التحكم المتصلة بالآيفون:
/// - اهتزاز «Rumble» الكلاسيكي (محرك ثقيل يسار + خفيف يمين).
/// - اهتزاز DualSense الدقيق (Haptics) الذي يصل كصوت PCM، نحوّله لشدة لحظية لكل جهة.
/// - إن لم توجد يد تدعم الاهتزاز يمكن (اختياريًا) تحويله لاهتزاز الآيفون نفسه.
final class HapticsBridge {
    private let queue = DispatchQueue(label: "nova.haptics", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    private final class Channel {
        let engine: CHHapticEngine
        var player: CHHapticAdvancedPatternPlayer?
        var lastSent: Float = -1
        let sharpness: Float

        init(engine: CHHapticEngine, sharpness: Float) {
            self.engine = engine
            self.sharpness = sharpness
        }

        func prepare() {
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = false
            engine.resetHandler = { [weak self] in self?.restart() }
            restart()
        }

        func restart() {
            do {
                try engine.start()
                let event = CHHapticEvent(eventType: .hapticContinuous,
                                          parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                                                       CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)],
                                          relativeTime: 0, duration: 30)
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let p = try engine.makeAdvancedPlayer(with: pattern)
                p.loopEnabled = true
                try p.start(atTime: CHHapticTimeImmediate)
                player = p
                lastSent = -1
                set(0)
            } catch {
                player = nil
            }
        }

        func set(_ intensity: Float) {
            let v = max(0, min(1, intensity))
            guard abs(v - lastSent) > 0.015 else { return }
            lastSent = v
            try? player?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: v, relativeTime: 0)],
                                        atTime: CHHapticTimeImmediate)
        }

        func stop() {
            try? player?.stop(atTime: CHHapticTimeImmediate)
            engine.stop(completionHandler: nil)
        }
    }

    private var left: Channel?
    private var right: Channel?
    private var phone: Channel?

    // الحالة الحالية (0…1)
    private var rumbleL: Float = 0, rumbleR: Float = 0
    private var hapticL: Float = 0, hapticR: Float = 0
    private var lastRumbleAt = Date.distantPast
    private var strength: Float = 1
    private var enabled = true
    private var observers: [NSObjectProtocol] = []

    func start(settings: NovaSettings) {
        enabled = settings.hapticsEnabled
        strength = Float(settings.hapticsStrength)
        guard enabled else { return }
        let phoneFallback = settings.phoneRumble
        queue.async { self.buildEngines(phoneFallback: phoneFallback) }
        let nc = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.buildEngines(phoneFallback: phoneFallback) }
            })
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        timer?.cancel()
        timer = nil
        queue.async {
            [self.left, self.right, self.phone].forEach { $0?.stop() }
            self.left = nil; self.right = nil; self.phone = nil
        }
    }

    /// اهتزاز كلاسيكي: يسار = محرك ثقيل منخفض التردد، يمين = خفيف عالي التردد (0…255).
    func rumble(left l: UInt8, right r: UInt8) {
        guard enabled else { return }
        queue.async {
            self.rumbleL = Float(l) / 255
            self.rumbleR = Float(r) / 255
            self.lastRumbleAt = Date()
        }
    }

    /// اهتزاز DualSense الدقيق: عينات int16 ستيريو (يسار/يمين) بتردد 3000Hz.
    func haptics(_ samples: UnsafePointer<Int16>, frames: Int) {
        guard enabled, frames > 0 else { return }
        var sumL: Int = 0, sumR: Int = 0
        for i in 0..<frames {
            sumL += abs(Int(samples[2 * i]))
            sumR += abs(Int(samples[2 * i + 1]))
        }
        // متوسط القيمة المطلقة ×2 ≈ السعة القصوى (نفس أسلوب chiaki)
        let l = min(1, Float(sumL * 2 / frames) / 32767)
        let r = min(1, Float(sumR * 2 / frames) / 32767)
        queue.async {
            self.hapticL = max(self.hapticL, l < 0.03 ? 0 : l)
            self.hapticR = max(self.hapticR, r < 0.03 ? 0 : r)
        }
    }

    // MARK: - داخلي

    private func buildEngines(phoneFallback: Bool) {
        [left, right, phone].forEach { $0?.stop() }
        left = nil; right = nil; phone = nil

        let pads = GCController.controllers().filter { $0.haptics != nil }
        // نفضّل DualSense إن وُجد
        let pad = pads.first { $0.extendedGamepad is GCDualSenseGamepad } ?? pads.first
        if let haptics = pad?.haptics {
            if let e = haptics.createEngine(withLocality: .leftHandle) { left = Channel(engine: e, sharpness: 0.25) }
            if let e = haptics.createEngine(withLocality: .rightHandle) { right = Channel(engine: e, sharpness: 0.75) }
            if left == nil, right == nil, let e = haptics.createEngine(withLocality: .default) {
                left = Channel(engine: e, sharpness: 0.5)
            }
        } else if phoneFallback, CHHapticEngine.capabilitiesForHardware().supportsHaptics,
                  let e = try? CHHapticEngine() {
            phone = Channel(engine: e, sharpness: 0.5)
        }
        [left, right, phone].forEach { $0?.prepare() }
    }

    private func tick() {
        // الاهتزاز الكلاسيكي يتوقف إن لم يحدّثه الجهاز (حماية من بقائه عالقًا)
        if Date().timeIntervalSince(lastRumbleAt) > 1.5 { rumbleL = 0; rumbleR = 0 }
        let outL = max(rumbleL, hapticL) * strength
        let outR = max(rumbleR, hapticR) * strength
        hapticL *= 0.82
        hapticR *= 0.82
        if hapticL < 0.01 { hapticL = 0 }
        if hapticR < 0.01 { hapticR = 0 }

        if let left, let right {
            left.set(outL); right.set(outR)
        } else if let single = left ?? phone {
            single.set(max(outL, outR))
        }
    }
}

/// يحوّل تأثيرات الأزرار التكيفية (L2/R2) القادمة من اللعبة إلى أوامر DualSense على iOS.
/// الصيغة: 10 بايت لكل زناد حسب نوع التأثير (Off / Feedback / Weapon / Vibration ونسخها البسيطة).
enum AdaptiveTriggers {
    struct Effect: Equatable {
        enum Kind: Equatable { case off, feedback, weapon, vibration }
        var kind: Kind = .off
        var start: Float = 0        // 0…1 موضع بدء المقاومة
        var end: Float = 1
        var strength: Float = 0     // 0…1
        var frequency: Float = 0    // 0…1
    }

    static func decode(type: UInt8, _ p: [UInt8]) -> Effect {
        guard p.count >= 10 else { return Effect() }
        func u16(_ i: Int) -> Int { Int(p[i]) | Int(p[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { Int(p[i]) | Int(p[i + 1]) << 8 | Int(p[i + 2]) << 16 | Int(p[i + 3]) << 24 }
        func zones(_ mask: Int) -> [Int] { (0..<10).filter { mask & (1 << $0) != 0 } }
        func zoneStrength(_ packed: Int, _ z: Int) -> Float { Float(((packed >> (3 * z)) & 0x7) + 1) / 8 }

        switch type {
        case 0x21, 0x22: // Feedback متعدد المناطق
            let active = zones(u16(0))
            guard let first = active.first else { return Effect() }
            let packed = u32(2)
            let s = active.map { zoneStrength(packed, $0) }.reduce(0, +) / Float(active.count)
            return Effect(kind: .feedback, start: Float(first) / 9, strength: s)
        case 0x25: // Weapon (مقاومة ثم «طقّة»)
            let active = zones(u16(0))
            guard let a = active.first, let b = active.last, b > a else { return Effect() }
            return Effect(kind: .weapon, start: Float(a) / 9, end: Float(b) / 9, strength: Float((Int(p[2]) & 0x7) + 1) / 8)
        case 0x26, 0x27: // Vibration متعدد المناطق
            let active = zones(u16(0))
            guard let first = active.first else { return Effect() }
            let packed = u32(2)
            let amp = active.map { zoneStrength(packed, $0) }.reduce(0, +) / Float(active.count)
            let freq = p[8] != 0 ? p[8] : p[9]
            return Effect(kind: .vibration, start: Float(first) / 9, strength: amp, frequency: Float(freq) / 255)
        case 0x01: // Feedback بسيط: بداية + قوة
            guard p[1] > 0 else { return Effect() }
            return Effect(kind: .feedback, start: Float(p[0]) / 255, strength: Float(p[1]) / 255)
        case 0x02: // Weapon بسيط: بداية + نهاية + قوة
            guard p[2] > 0, p[1] > p[0] else { return Effect() }
            return Effect(kind: .weapon, start: Float(p[0]) / 255, end: Float(p[1]) / 255, strength: Float(p[2]) / 255)
        case 0x06: // Vibration بسيط: تردد + سعة + بداية
            guard p[1] > 0 else { return Effect() }
            return Effect(kind: .vibration, start: Float(p[2]) / 255, strength: Float(p[1]) / 255, frequency: Float(p[0]) / 255)
        case 0x23, 0x24: // Bow / Galloping: تقريبهما كمقاومة من موضع البداية
            let active = zones(u16(0))
            guard let first = active.first else { return Effect() }
            return Effect(kind: .feedback, start: Float(first) / 9, strength: Float((Int(p[2]) & 0x7) + 1) / 8)
        default: // 0x05 = إيقاف، وأي نوع غير معروف
            return Effect()
        }
    }

    static func apply(_ e: Effect, to trigger: GCDualSenseAdaptiveTrigger, scale: Float) {
        let s = max(0, min(1, e.strength * scale))
        switch e.kind {
        case .off:
            trigger.setModeOff()
        case .feedback:
            if s <= 0.01 { trigger.setModeOff(); return }
            trigger.setModeFeedbackWithStartPosition(e.start, resistiveStrength: s)
        case .weapon:
            if s <= 0.01 { trigger.setModeOff(); return }
            trigger.setModeWeaponWithStartPosition(e.start, endPosition: max(e.end, e.start + 0.1), resistiveStrength: s)
        case .vibration:
            if s <= 0.01 { trigger.setModeOff(); return }
            trigger.setModeVibrationWithStartPosition(e.start, amplitude: s, frequency: max(0.05, e.frequency))
        }
    }

    /// يطبق التأثير على كل DualSense متصل.
    static func set(left: Effect, right: Effect, scale: Float) {
        DispatchQueue.main.async {
            for c in GCController.controllers() {
                guard let ds = c.extendedGamepad as? GCDualSenseGamepad else { continue }
                apply(left, to: ds.leftTrigger, scale: scale)
                apply(right, to: ds.rightTrigger, scale: scale)
            }
        }
    }

    static func reset() {
        set(left: Effect(), right: Effect(), scale: 0)
    }
}
