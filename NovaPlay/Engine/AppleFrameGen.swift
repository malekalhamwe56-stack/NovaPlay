import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// توليد الفريمات بذكاء Apple (VideoToolbox «Low Latency Frame Interpolation»، iOS 26+):
/// نموذج تعلّم آلي على المحرك العصبي بيرسم فريم وسطي بين كل فريمين جايين من البلايستيشن.
/// أدق من توليد الفريمات العادي (تتبّع حركة بالمربعات على كرت الشاشة) بالحواف والأجسام السريعة،
/// بس الفريم الحقيقي بيستنى وقت المعالجة. لهيك أول الجلسة منفحص الجهاز على فريمات اللعبة نفسها:
/// إذا النموذج ما بيشتغل بهي الدقة أو أبطأ من الميزانية، منرجع للطريقة العادية لحالنا ومنكتب السبب بالسجل.
final class AppleFrameGen {
    enum State { case idle, warming, active, unavailable }

    /// تسليم الفريمات للشاشات: إما [الحقيقي] أو [الوسطي، الحقيقي] بالترتيب.
    var deliver: (([CVPixelBuffer], Bool) -> Void)?

    private let lock = NSLock()
    private var _state: State = .idle
    var state: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }
    private func setState(_ s: State) {
        lock.lock(); _state = s; lock.unlock()
    }

    /// كل شي تحت هون بيتغير على هالطابور بس.
    private let queue = DispatchQueue(label: "nova.apple-framegen", qos: .userInteractive)

    private var processor: VTFrameProcessor?
    private var srcPool: CVPixelBufferPool?
    private var dstPool: CVPixelBufferPool?
    private var bgraPool: CVPixelBufferPool?
    private var toModel: VTPixelTransferSession?
    private var toBGRA: VTPixelTransferSession?
    private var width = 0, height = 0
    private var generation = 0

    private var prev: CVPixelBuffer?
    private var busy = false
    private var waiting: CVPixelBuffer?
    private var pts: Int64 = 0

    private var warmStart: CFAbsoluteTime = 0
    private var okRuns = 0
    private var emaMs: Double = 0
    private var slowSince: CFAbsoluteTime = 0
    private var lastFrameTime: CFAbsoluteTime = 0
    private var frameInterval: Double = 1.0 / 60
    private var dropped = 0

    /// أقصى وقت معالجة مقبول: 60٪ من وقت الفريم (10ms على 60 فريم)، لحتى ما يتأخر اللعب.
    private var budgetMs: Double { min(12, frameInterval * 1000 * 0.6) }

    /// من خيط الفيديو لكل فريم. يرجع true إذا الذكاء رح يسلّم الفريم بنفسه (مع فريم وسطي قبله).
    func submit(_ pb: CVPixelBuffer) -> Bool {
        switch state {
        case .unavailable:
            return false
        case .idle:
            setState(.warming)
            queue.async { self.setup(for: pb) }
            return false
        case .warming:
            queue.async { self.feed(pb, show: false) }
            return false
        case .active:
            queue.async { self.feed(pb, show: true) }
            return true
        }
    }

    /// آخر الجلسة: نسكّر النموذج، والجلسة الجاية بتنفحص من جديد.
    func reset() {
        queue.async {
            self.teardown()
            self.setState(.idle)
        }
    }

    // MARK: - التجهيز

    private func setup(for pb: CVPixelBuffer) {
        teardown()
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
            fail("not supported on this device"); return
        }
        guard let config = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h,
                                                                        numberOfInterpolatedFrames: 1) else {
            fail("not supported at \(w)x\(h)"); return
        }
        let p = VTFrameProcessor()
        do {
            try p.startSession(configuration: config)
        } catch {
            fail("start failed: \(Self.describe(error))"); return
        }

        var srcAttrs: [String: Any] = config.sourcePixelBufferAttributes.mapValues { $0 as Any }
        var dstAttrs: [String: Any] = config.destinationPixelBufferAttributes.mapValues { $0 as Any }
        if srcAttrs[kCVPixelBufferWidthKey as String] == nil { srcAttrs[kCVPixelBufferWidthKey as String] = w }
        if srcAttrs[kCVPixelBufferHeightKey as String] == nil { srcAttrs[kCVPixelBufferHeightKey as String] = h }
        if dstAttrs[kCVPixelBufferWidthKey as String] == nil { dstAttrs[kCVPixelBufferWidthKey as String] = w }
        if dstAttrs[kCVPixelBufferHeightKey as String] == nil { dstAttrs[kCVPixelBufferHeightKey as String] = h }
        let poolAttrs = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4] as CFDictionary
        var newSrc: CVPixelBufferPool?, newDst: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs, srcAttrs as CFDictionary, &newSrc)
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs, dstAttrs as CFDictionary, &newDst)
        var newA: VTPixelTransferSession?, newB: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &newA)
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &newB)
        guard let sp = newSrc, let dp = newDst, let a = newA, let b = newB,
              let bp = PixelBufferPool.make(width: w, height: h) else {
            p.endSession()
            fail("buffers"); return
        }
        _ = VTSessionSetProperty(a, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix,
                                 value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        processor = p
        srcPool = sp; dstPool = dp; bgraPool = bp
        toModel = a; toBGRA = b
        width = w; height = h
        warmStart = CFAbsoluteTimeGetCurrent()
        okRuns = 0; emaMs = 0; slowSince = 0; dropped = 0
        ConnectionLog.add("apple fg: testing \(w)x\(h), formats in=\(Self.formats(srcAttrs)) out=\(Self.formats(dstAttrs))")
        feed(pb, show: false)
    }

    private func teardown() {
        generation += 1
        processor?.endSession()
        processor = nil
        if let s = toModel { VTPixelTransferSessionInvalidate(s) }
        if let s = toBGRA { VTPixelTransferSessionInvalidate(s) }
        toModel = nil; toBGRA = nil
        srcPool = nil; dstPool = nil; bgraPool = nil
        prev = nil; busy = false; waiting = nil
        lastFrameTime = 0
    }

    private func fail(_ why: String) {
        ConnectionLog.add("apple fg: off (\(why)), using built-in frame generation")
        let w = waiting
        teardown()
        setState(.unavailable)
        if let w { deliver?([w], false) }
    }

    // MARK: - المعالجة

    private func feed(_ pb: CVPixelBuffer, show: Bool) {
        guard processor != nil else {
            if show { deliver?([pb], false) }
            return
        }
        guard CVPixelBufferGetWidth(pb) == width, CVPixelBufferGetHeight(pb) == height else {
            fail("resolution changed")
            if show { deliver?([pb], false) }
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        if lastFrameTime > 0 {
            let d = now - lastFrameTime
            if d > 0.25 { prev = nil }   // وقفة (قائمة/انقطاع): ما منخلط فريم قديم مع جديد
            else if d > 0.004 { frameInterval = frameInterval * 0.9 + d * 0.1 }
        }
        lastFrameTime = now

        if busy {
            if show {
                if waiting != nil { dropped += 1 }
                waiting = pb
            }
            return
        }
        run(pb, show: show)
    }

    private func run(_ pb: CVPixelBuffer, show: Bool) {
        guard let processor, let toModel, let cur = Self.buffer(from: srcPool),
              VTPixelTransferSessionTransferImage(toModel, from: pb, to: cur) == noErr else {
            if show { deliver?([pb], false) }
            return
        }
        CVBufferSetAttachment(cur, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        guard let previous = prev else {
            prev = cur
            if show { deliver?([pb], false) }
            return
        }
        prev = cur
        guard let mid = Self.buffer(from: dstPool) else {
            if show { deliver?([pb], false) }
            return
        }
        CVBufferPropagateAttachments(cur, mid)
        pts += 2
        guard let fSrc = VTFrameProcessorFrame(buffer: cur, presentationTimeStamp: CMTime(value: pts, timescale: 120)),
              let fPrev = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: CMTime(value: pts - 2, timescale: 120)),
              let fMid = VTFrameProcessorFrame(buffer: mid, presentationTimeStamp: CMTime(value: pts - 1, timescale: 120)),
              let params = VTLowLatencyFrameInterpolationParameters(sourceFrame: fSrc, previousFrame: fPrev,
                                                                     interpolationPhase: [0.5], destinationFrames: [fMid])
        else {
            if show { deliver?([pb], false) }
            return
        }
        busy = true
        let gen = generation
        let t0 = CFAbsoluteTimeGetCurrent()
        processor.process(parameters: params, completionHandler: { [weak self] _, error in
            guard let self else { return }
            self.queue.async { self.finished(pb, mid: mid, t0: t0, gen: gen, error: error, show: show) }
        })
    }

    private func finished(_ pb: CVPixelBuffer, mid: CVPixelBuffer, t0: CFAbsoluteTime, gen: Int, error: Error?, show: Bool) {
        // نتيجة جلسة انسكرت (تغيرت الدقة أو وقف اللعب): منتجاهلها
        guard gen == generation else { return }
        busy = false
        if let error {
            switch state {
            case .warming:
                // أول كم ثانية النموذج عم يتحمّل وبيرجع خطأ: منستنى لحد 8 ثواني
                if CFAbsoluteTimeGetCurrent() - warmStart > 8 { fail("model not ready: \(Self.describe(error))") }
            case .active:
                fail("error: \(Self.describe(error))")
            default:
                break
            }
            if show { deliver?([pb], false) }
        } else {
            var frames = [pb]
            if show, let toBGRA, let out = Self.buffer(from: bgraPool),
               VTPixelTransferSessionTransferImage(toBGRA, from: mid, to: out) == noErr {
                frames = [out, pb]
            }
            if show { deliver?(frames, frames.count == 2) }
            measure((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        }
        guard processor != nil, let w = waiting else { return }
        waiting = nil
        if state == .active { run(w, show: true) } else { deliver?([w], false) }
    }

    private func measure(_ ms: Double) {
        let budget = budgetMs
        switch state {
        case .warming:
            okRuns += 1
            // أول المحاولات أبطأ (النموذج لسا عم يسخن): منبلّش نحسب بعد 5
            emaMs = okRuns <= 5 ? ms : emaMs * 0.85 + ms * 0.15
            guard okRuns >= 25 else { return }
            if emaMs <= budget {
                setState(.active)
                ConnectionLog.add("apple fg: on \(width)x\(height), \(Self.ms(emaMs)) per frame (budget \(Self.ms(budget)))")
            } else {
                fail("too slow: \(Self.ms(emaMs)) per frame, budget \(Self.ms(budget))")
            }
        case .active:
            emaMs = emaMs * 0.9 + ms * 0.1
            let now = CFAbsoluteTimeGetCurrent()
            if emaMs > budget * 1.35 {
                if slowSince == 0 { slowSince = now }
                else if now - slowSince > 3 { fail("slowed down: \(Self.ms(emaMs)) per frame (heat?)") }
            } else {
                slowSince = 0
            }
        default:
            break
        }
    }

    // MARK: - أدوات

    private static func buffer(from pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        return pb
    }

    private static func ms(_ v: Double) -> String { String(format: "%.1fms", v) }

    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code)"
    }

    /// صيغ البكسل المطلوبة (fourcc) للسجل.
    private static func formats(_ attrs: [String: Any]) -> String {
        let v = attrs[kCVPixelBufferPixelFormatTypeKey as String]
        let list: [UInt32]
        if let n = v as? NSNumber { list = [n.uint32Value] }
        else if let a = v as? [NSNumber] { list = a.map(\.uint32Value) }
        else { return "?" }
        return list.map { f in
            let bytes = [24, 16, 8, 0].map { UInt8((f >> UInt32($0)) & 0xFF) }
            return String(bytes: bytes, encoding: .ascii) ?? "\(f)"
        }.joined(separator: ",")
    }
}
