import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// ذكاء Apple للفيديو (VideoToolbox «Low Latency»، iOS 26+): نماذج تعلّم آلي على المحرك العصبي.
/// - توليد الفريمات: فريم وسطي بين كل فريمين جايين من البلايستيشن (أدق بالحركة السريعة من تتبّع المربعات).
/// - ترقية الدقة: ×2 من 1080p لـ 4K.
/// - الاثنين سوا بخطوة وحدة إذا الجهاز بيدعمها.
/// أول كل جلسة منفحص الجهاز على فريمات اللعبة نفسها: الوضع بيشتغل بس إذا النموذج بيدعم هالدقة
/// وأسرع من 60٪ من وقت الفريم. وإلا منجرّب الوضع يلي بعده، وبالآخر منرجع لـ MetalFX
/// وتوليد الفريمات العادي، ومنكتب السبب بسجل الاتصال («apple ai»).
final class AppleVideoAI {
    enum Mode: String { case fgsr = "frames+4K", sr = "4K", fg = "frames" }
    enum State { case idle, warming, active, unavailable }

    struct Want: Equatable { var frames: Bool; var upscale: Bool }

    /// تسليم للشاشات: (الفريمات بالترتيب، فيها فريم وسطي مولّد؟، مرقّاة بالذكاء؟)
    var deliver: (([CVPixelBuffer], Bool, Bool) -> Void)?

    private let lock = NSLock()
    private var _state: State = .idle
    private var _want = Want(frames: false, upscale: false)
    private var state: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }
    private func setState(_ s: State) {
        lock.lock(); _state = s; lock.unlock()
    }

    /// كل شي تحت هون بيتغير على هالطابور بس.
    private let queue = DispatchQueue(label: "nova.apple-video-ai", qos: .userInteractive)

    private var candidates: [Mode] = []
    private var candidateIndex = 0
    private var mode: Mode = .fg

    private var fgProcessor: VTFrameProcessor?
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

    /// أقصى وقت معالجة مقبول: 60٪ من وقت الفريم (10ms على 60 فريم)، لحتى ما يتأخر اللعب.
    private var budgetMs: Double { min(12, frameInterval * 1000 * 0.6) }

    /// من خيط الفيديو لكل فريم. يرجع true إذا الذكاء رح يسلّم الفريم بنفسه.
    func submit(_ pb: CVPixelBuffer, want: Want) -> Bool {
        lock.lock()
        if want != _want {
            // تغيّرت الإعدادات أثناء اللعب: منفحص من جديد
            _want = want
            _state = .idle
            lock.unlock()
            queue.async {
                self.teardown()
                self.candidates = Self.candidates(for: want)
                self.candidateIndex = 0
            }
            lock.lock()
        }
        let st = _state
        if st == .idle { _state = .warming }
        lock.unlock()

        switch st {
        case .unavailable:
            return false
        case .idle:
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

    /// آخر الجلسة: نسكّر النماذج، والجلسة الجاية بتنفحص من جديد.
    func reset() {
        lock.lock()
        _state = .idle
        _want = Want(frames: false, upscale: false)
        lock.unlock()
        queue.async { self.teardown() }
    }

    private static func candidates(for w: Want) -> [Mode] {
        switch (w.frames, w.upscale) {
        case (true, true): return [.fgsr, .sr, .fg]
        case (false, true): return [.sr]
        case (true, false): return [.fg]
        default: return []
        }
    }

    // MARK: - التجهيز

    private func setup(for pb: CVPixelBuffer) {
        teardown()
        guard candidateIndex < candidates.count else {
            setState(.unavailable); return
        }
        mode = candidates[candidateIndex]
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let scale = mode == .fg ? 1 : 2
        let p = VTFrameProcessor()
        var srcAttrs: [String: Any] = [:]
        var dstAttrs: [String: Any] = [:]

        switch mode {
        case .fg, .fgsr:
            guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
                fail("frame interpolation not supported on this device"); return
            }
            let made = mode == .fg
                ? VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, numberOfInterpolatedFrames: 1)
                : VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, spatialScaleFactor: 2)
            guard let config = made else { fail("not supported at \(w)x\(h)"); return }
            do { try p.startSession(configuration: config) } catch {
                fail("start failed: \(Self.describe(error))"); return
            }
            srcAttrs = config.sourcePixelBufferAttributes.mapValues { $0 as Any }
            dstAttrs = config.destinationPixelBufferAttributes.mapValues { $0 as Any }
        case .sr:
            guard VTLowLatencySuperResolutionScalerConfiguration.isSupported else {
                fail("super resolution not supported on this device"); return
            }
            let factors = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: w, frameHeight: h)
            guard factors.contains(2) else {
                fail("x2 not supported at \(w)x\(h) (supported: \(factors.map { "\($0)" }.joined(separator: ",")))"); return
            }
            let config = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: w, frameHeight: h, scaleFactor: 2)
            do { try p.startSession(configuration: config) } catch {
                fail("start failed: \(Self.describe(error))"); return
            }
            srcAttrs = config.sourcePixelBufferAttributes.mapValues { $0 as Any }
            dstAttrs = config.destinationPixelBufferAttributes.mapValues { $0 as Any }
        }

        let ow = w * scale, oh = h * scale
        if srcAttrs[kCVPixelBufferWidthKey as String] == nil { srcAttrs[kCVPixelBufferWidthKey as String] = w }
        if srcAttrs[kCVPixelBufferHeightKey as String] == nil { srcAttrs[kCVPixelBufferHeightKey as String] = h }
        if dstAttrs[kCVPixelBufferWidthKey as String] == nil { dstAttrs[kCVPixelBufferWidthKey as String] = ow }
        if dstAttrs[kCVPixelBufferHeightKey as String] == nil { dstAttrs[kCVPixelBufferHeightKey as String] = oh }
        let poolAttrs = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4] as CFDictionary
        var newSrc: CVPixelBufferPool?, newDst: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs, srcAttrs as CFDictionary, &newSrc)
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs, dstAttrs as CFDictionary, &newDst)
        var newA: VTPixelTransferSession?, newB: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &newA)
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &newB)
        guard let sp = newSrc, let dp = newDst, let a = newA, let b = newB,
              let bp = PixelBufferPool.make(width: ow, height: oh) else {
            p.endSession()
            fail("buffers"); return
        }
        _ = VTSessionSetProperty(a, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix,
                                 value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        fgProcessor = p
        srcPool = sp; dstPool = dp; bgraPool = bp
        toModel = a; toBGRA = b
        width = w; height = h
        warmStart = CFAbsoluteTimeGetCurrent()
        okRuns = 0; emaMs = 0; slowSince = 0
        ConnectionLog.add("apple ai: testing \(mode.rawValue) at \(w)x\(h) -> \(ow)x\(oh), formats in=\(Self.formats(srcAttrs)) out=\(Self.formats(dstAttrs))")
        feed(pb, show: false)
    }

    private func teardown() {
        generation += 1
        fgProcessor?.endSession()
        fgProcessor = nil
        if let s = toModel { VTPixelTransferSessionInvalidate(s) }
        if let s = toBGRA { VTPixelTransferSessionInvalidate(s) }
        toModel = nil; toBGRA = nil
        srcPool = nil; dstPool = nil; bgraPool = nil
        prev = nil; busy = false; waiting = nil
        lastFrameTime = 0
    }

    /// الوضع الحالي ما زبط: منجرّب يلي بعده مع الفريم الجاي، أو منرجع للطرق العادية.
    private func fail(_ why: String) {
        let w = waiting
        teardown()
        if candidateIndex + 1 < candidates.count {
            ConnectionLog.add("apple ai: \(mode.rawValue) off (\(why)), trying \(candidates[candidateIndex + 1].rawValue)")
            candidateIndex += 1
            setState(.idle)
        } else {
            ConnectionLog.add("apple ai: \(mode.rawValue) off (\(why)), using MetalFX and built-in frame generation")
            setState(.unavailable)
        }
        if let w { deliver?([w], false, false) }
    }

    // MARK: - المعالجة

    private func feed(_ pb: CVPixelBuffer, show: Bool) {
        guard fgProcessor != nil else {
            if show { deliver?([pb], false, false) }
            return
        }
        guard CVPixelBufferGetWidth(pb) == width, CVPixelBufferGetHeight(pb) == height else {
            fail("resolution changed")
            if show { deliver?([pb], false, false) }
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
            if show { waiting = pb }
            return
        }
        run(pb, show: show)
    }

    private func run(_ pb: CVPixelBuffer, show: Bool) {
        guard let processor = fgProcessor, let toModel, let cur = Self.buffer(from: srcPool),
              VTPixelTransferSessionTransferImage(toModel, from: pb, to: cur) == noErr else {
            if show { deliver?([pb], false, false) }
            return
        }
        CVBufferSetAttachment(cur, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        var outputs: [CVPixelBuffer] = []
        let params: any VTFrameProcessorParameters
        pts += 2
        let tNow = CMTime(value: pts, timescale: 120)

        switch mode {
        case .sr:
            guard let up = Self.buffer(from: dstPool),
                  let fSrc = VTFrameProcessorFrame(buffer: cur, presentationTimeStamp: tNow),
                  let fDst = VTFrameProcessorFrame(buffer: up, presentationTimeStamp: tNow) else {
                if show { deliver?([pb], false, false) }
                return
            }
            CVBufferPropagateAttachments(cur, up)
            outputs = [up]
            params = VTLowLatencySuperResolutionScalerParameters(sourceFrame: fSrc, destinationFrame: fDst)

        case .fg, .fgsr:
            guard let previous = prev else {
                prev = cur
                if show { deliver?([pb], false, false) }
                return
            }
            prev = cur
            // ترقية + توليد: الوسطي والحقيقي الاثنين بيطلعوا مرقّيين
            let count = mode == .fgsr ? 2 : 1
            var frames: [VTFrameProcessorFrame] = []
            for i in 0..<count {
                guard let out = Self.buffer(from: dstPool),
                      let f = VTFrameProcessorFrame(buffer: out, presentationTimeStamp: CMTime(value: pts - 1 + Int64(i), timescale: 120))
                else { break }
                CVBufferPropagateAttachments(cur, out)
                outputs.append(out)
                frames.append(f)
            }
            guard frames.count == count,
                  let fSrc = VTFrameProcessorFrame(buffer: cur, presentationTimeStamp: tNow),
                  let fPrev = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: CMTime(value: pts - 2, timescale: 120)),
                  let p = VTLowLatencyFrameInterpolationParameters(sourceFrame: fSrc, previousFrame: fPrev,
                                                                    interpolationPhase: [0.5], destinationFrames: frames)
            else {
                if state == .warming && mode == .fgsr { fail("parameters") }
                if show { deliver?([pb], false, false) }
                return
            }
            params = p
        }

        busy = true
        let gen = generation
        let t0 = CFAbsoluteTimeGetCurrent()
        processor.process(parameters: params, completionHandler: { [weak self] _, error in
            guard let self else { return }
            self.queue.async { self.finished(pb, outputs: outputs, t0: t0, gen: gen, error: error, show: show) }
        })
    }

    private func finished(_ pb: CVPixelBuffer, outputs: [CVPixelBuffer], t0: CFAbsoluteTime, gen: Int,
                          error: Error?, show: Bool) {
        // نتيجة جلسة انسكرت (تغيرت الدقة أو الإعدادات أو وقف اللعب): منتجاهلها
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
            if show { deliver?([pb], false, false) }
        } else {
            // بالفحص منحوّل كمان لنحسب الوقت الحقيقي، بس ما منعرض
            var converted: [CVPixelBuffer] = []
            if let toBGRA {
                for o in outputs {
                    guard let out = Self.buffer(from: bgraPool),
                          VTPixelTransferSessionTransferImage(toBGRA, from: o, to: out) == noErr else { break }
                    converted.append(out)
                }
            }
            if show {
                switch mode {
                case .fg where converted.count == 1: deliver?([converted[0], pb], true, false)
                case .fgsr where converted.count == 2: deliver?(converted, true, true)
                case .sr where converted.count == 1: deliver?(converted, false, true)
                default: deliver?([pb], false, false)
                }
            }
            if converted.count == outputs.count {
                measure((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            } else if state == .warming {
                fail("could not convert the output")
            }
        }
        guard fgProcessor != nil, let w = waiting else { return }
        waiting = nil
        if state == .active { run(w, show: true) } else { deliver?([w], false, false) }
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
                ConnectionLog.add("apple ai: \(mode.rawValue) ON at \(width)x\(height), \(Self.ms(emaMs)) per frame (budget \(Self.ms(budget)))")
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
