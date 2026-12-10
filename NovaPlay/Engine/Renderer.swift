import MetalKit
import MetalFX
import CoreVideo
import QuartzCore

/// يطابق struct FinalParams في Shaders.metal (96 بايت).
struct FinalParams {
    var rectOrigin: SIMD2<Float>
    var rectSize: SIMD2<Float>
    var eyeSize: SIMD2<Float>
    var center: SIMD2<Float>
    var kRed: Float
    var kBlue: Float
    var falloff: Float
    var sharpen: Float
    var caEnabled: UInt32
    var sbs: UInt32
    // ألوان الصورة (PictureGrade)
    var exposure: Float      // مضاعف السطوع بالضوء الخطي
    var contrast: Float
    var saturation: Float
    var black: Float         // رفع/تعميق الأسود
    var gammaExp: Float      // غاما الشاشة المطلوبة ÷ 2.2
    var wbR: Float
    var wbG: Float
    var wbB: Float
    var grade: UInt32        // 0 = بدون تعديل (أسرع)
}

/// يطابق struct ProbeParams في Shaders.metal (56 بايت).
struct ProbeParams {
    var eyeSize: SIMD2<Float>
    var point: SIMD2<Float>
    var refPoint: SIMD2<Float>
    var offset: Float
    var spacing: Float
    var halfLen: Float
    var sigma: Float
    var axis: UInt32
    var channel: UInt32
    var sbs: UInt32
    var pad: UInt32 = 0
}

struct RenderStats: Equatable {
    var displayFPS: Double = 0
    var sourceFPS: Double = 0
    var inputSize = CGSize.zero
    var outputSize = CGSize.zero
    var renderSize = CGSize.zero     // الدقة يلي انرسمت فيها الصورة قبل ما تنعمل بحجم الشاشة (الترقية القصوى لحد 4K)
    var gpuMs: Double = 0
    var isExternal = false
    var frameGenActive = false
    var upscaleActive = false
    var aiFrameGen = false           // الفريمات الوسطية جاية من ذكاء Apple
    var aiUpscale = false            // الصورة مرقّاة لـ 4K بذكاء Apple
}

/// خط المعالجة الكامل على كرت الشاشة:
/// فريم المصدر ← (توليد فريم وسطي) ← ترقية MetalFX ← تصحيح لوني شعاعي + حدة ← الشاشة.
final class Renderer: NSObject, MTKViewDelegate {
    let isExternal: Bool
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    private let finalPSO: MTLComputePipelineState
    private let lumaPSO: MTLComputePipelineState
    private let motionPSO: MTLComputePipelineState
    private let interpPSO: MTLComputePipelineState
    private let probePSO: MTLComputePipelineState
    private var lastProbeKey = ""

    // يكتب فيه خيط الفيديو، ويقرأ منه خيط الرسم
    private let lock = NSLock()
    /// فريمات ما انعرضت لسا: فريم واحد، أو [وسطي من ذكاء Apple، حقيقي] بيتعرضوا على تحديثين متتاليين.
    private var pending: [CVPixelBuffer] = []
    private var pendingAI = false
    private var aiFramesSeen = 0
    private var aiUpscaleSeen = 0
    private var receivedCount = 0
    private var gpuAccum: Double = 0
    private var gpuSamples = 0

    // موارد بحجم المصدر
    private var srcW = 0, srcH = 0
    private var srcTextures: [MTLTexture] = []
    private var lumaTextures: [MTLTexture] = []
    private var motionTex: MTLTexture?
    private var midTex: MTLTexture?
    private var curIndex = 0
    private var framesCopied = 0
    private var showRealNext = false
    private var lastDrawKey = ""

    // MetalFX
    private var scaler: MTLFXSpatialScaler?
    private var scalerOut: MTLTexture?
    private var scalerKey = ""

    // إحصائيات
    private var presented = 0
    private var lastStatTime = CACurrentMediaTime()
    private var lastOutput = CGSize.zero
    private var lastRender = CGSize.zero
    private var frameGenActive = false
    private var upscaleActive = false

    init?(isExternal: Bool) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let lib = device.makeDefaultLibrary() else { return nil }
        func pso(_ name: String) -> MTLComputePipelineState? {
            guard let f = lib.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: f)
        }
        guard let f = pso("finalPass"), let l = pso("lumaDown"),
              let m = pso("motionSearch"), let i = pso("interpolateFrames"),
              let pr = pso("probePass") else { return nil }
        self.isExternal = isExternal
        self.device = device
        self.queue = queue
        self.finalPSO = f; self.lumaPSO = l; self.motionPSO = m; self.interpPSO = i; self.probePSO = pr
        super.init()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// يُستدعى من خيط المصدر لكل فريم جديد.
    func enqueue(_ pb: CVPixelBuffer) {
        enqueue([pb], generated: false, upscaled: false)
    }

    /// فريمات ذكاء Apple: [وسطي، حقيقي] أو فريم مرقّى. إذا الشاشة لسا ما عرضت يلي قبلهم، منعرض الحقيقي الجديد بس.
    func enqueue(_ frames: [CVPixelBuffer], generated: Bool, upscaled: Bool) {
        guard let last = frames.last else { return }
        lock.lock()
        pending = generated && pending.isEmpty ? frames : [last]   // الأحدث بيربح
        pendingAI = generated
        receivedCount += 1
        if generated { aiFramesSeen += 1 }
        if upscaled { aiUpscaleSeen += 1 }
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        lastDrawKey = ""
    }

    func draw(in view: MTKView) {
        updateStats()
        let s = AppSettings.shared.current

        // معالج معايرة الألوان: نرسم خطوط الاختبار مباشرة على شاشة النظارة بدل الصورة
        if isExternal, let probe = StreamEngine.shared.caProbe {
            lock.lock(); pending.removeAll(); lock.unlock()
            drawProbe(view, probe, sbsAllowed: s.externalMode == 0)
            return
        }
        lastProbeKey = ""

        let limited = s.thermalAware && SystemMonitor.shared.isThermallyLimited
        var frameGen = s.frameGen && !limited
        let upscale = s.upscale && !limited
        // التصحيح اللوني للنظارة فقط؛ التلفزيون لا يحتاجه
        let applyCA = s.caEnabled && ((isExternal && s.externalMode == 0) || StreamEngine.shared.calibrationMode)

        lock.lock()
        let pb = pending.isEmpty ? nil : pending.removeFirst()
        let fromAI = pendingAI
        lock.unlock()
        // الفريمات الوسطية جاهزة من ذكاء Apple: ما منولّد فوقها
        if fromAI { frameGen = false; showRealNext = false }

        guard let cb = queue.makeCommandBuffer() else { return }

        var newFrame = false
        var cvRef: CVMetalTexture?
        if let pb {
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
            if w != srcW || h != srcH { allocate(w: w, h: h) }
            if let tex = makeTexture(pb, &cvRef), let blit = cb.makeBlitCommandEncoder() {
                curIndex = 1 - curIndex
                blit.copy(from: tex, to: srcTextures[curIndex])
                blit.endEncoding()
                framesCopied += 1
                newFrame = true
            }
        }
        guard !srcTextures.isEmpty, framesCopied > 0 else { cb.commit(); return }

        let calibrating = StreamEngine.shared.calibrationMode
        let drawKey = "\(s.caRed)|\(s.caBlue)|\(s.caFalloff)|\(s.caCenterX)|\(s.caCenterY)|\(s.sharpen)|\(s.caEnabled)|\(s.upscale)|\(s.upscaleQuality)|\(s.screenInches)|\(PictureGrade.key(s))|\(calibrating)|\(view.drawableSize)"
        let cur = srcTextures[curIndex]
        let prev = srcTextures[1 - curIndex]
        var display = cur

        if newFrame && frameGen && framesCopied >= 2, let mid = midTex {
            encodeInterpolation(cb, prev: prev, cur: cur, into: mid)
            display = mid
            showRealNext = true
        } else if showRealNext {
            showRealNext = false
        } else if !newFrame && drawKey == lastDrawKey {
            // لا جديد: لا نعيد الرسم لتوفير البطارية
            cb.commit()
            return
        }
        frameGenActive = frameGen
        lastDrawKey = drawKey

        guard let drawable = view.currentDrawable else { cb.commit(); return }
        let out = drawable.texture
        let W = Double(out.width), H = Double(out.height)

        // وضع 3D بالنظارة (جنبًا إلى جنب، 32:9): نفس الصورة لكل عين، وكل عين بتصحيحها
        let sbs = isExternal && s.externalMode == 0 && W / H > 3.0
        let eyeW = sbs ? W / 2 : W

        // ملاءمة الصورة مع الحفاظ على النسبة
        let aspect = Double(srcW) / Double(srcH)
        var rw = eyeW, rh = eyeW / aspect
        if rh > H { rh = H; rw = H * aspect }
        if isExternal {
            // النظارة: حجم الشاشة الافتراضية (شبكة المعايرة دائمًا بالحجم الكامل لتغطي العدسة كلها).
            // التلفزيون: هامش للأطراف المقصوصة (Overscan)
            let k = s.externalMode == 0 ? (calibrating ? 1.0 : s.screenScale) : (1 - 2 * s.tvOverscan)
            rw *= k; rh *= k
        }
        let rx = (eyeW - rw) / 2, ry = (H - rh) / 2

        var sampleTex = display
        upscaleActive = false
        let outW = Int(rw.rounded()), outH = Int(rh.rounded())
        // جودة قصوى: MetalFX يرسم بضعف دقة الشاشة (حتى حجم 4K)، والمرحلة الأخيرة تنعّمها لبكسلات الشاشة
        var upW = outW, upH = outH
        if upscale && s.upscaleQuality == 1 {
            let budget = 3840.0 * 2160.0
            let ss = min(2.0, (budget / Double(max(outW * outH, 1))).squareRoot())
            if ss > 1.15 { upW = Int(Double(outW) * ss); upH = Int(Double(outH) * ss) }
        }
        if upscale, upW > srcW, upH > srcH, let up = encodeUpscale(cb, input: display, outW: upW, outH: upH) {
            sampleTex = up
            upscaleActive = true
        }
        lastOutput = CGSize(width: outW, height: outH)
        lastRender = CGSize(width: sampleTex.width, height: sampleTex.height)

        var p = FinalParams(rectOrigin: SIMD2(Float(rx), Float(ry)),
                            rectSize: SIMD2(Float(rw), Float(rh)),
                            eyeSize: SIMD2(Float(eyeW), Float(H)),
                            center: SIMD2(Float(s.caCenterX / 100), Float(s.caCenterY / 100)),
                            kRed: Float(-s.caRed / 100),
                            kBlue: Float(-s.caBlue / 100),
                            falloff: Float(s.caFalloff),
                            sharpen: Float(s.sharpen),
                            caEnabled: applyCA ? 1 : 0,
                            sbs: sbs ? 1 : 0,
                            exposure: 1, contrast: 1, saturation: 1, black: 0, gammaExp: 1,
                            wbR: 1, wbG: 1, wbB: 1, grade: 0)
        PictureGrade.apply(s, to: &p)
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(finalPSO)
            enc.setTexture(sampleTex, index: 0)
            enc.setTexture(out, index: 1)
            enc.setBytes(&p, length: MemoryLayout<FinalParams>.stride, index: 0)
            dispatch(enc, finalPSO, out.width, out.height)
            enc.endEncoding()
        }

        cb.addCompletedHandler { [weak self] buffer in
            _ = cvRef // يبقى فريم المصدر حيًا حتى ينتهي كرت الشاشة
            let ms = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            guard let self, ms > 0 else { return }
            self.lock.lock(); self.gpuAccum += ms; self.gpuSamples += 1; self.lock.unlock()
        }
        cb.present(drawable)
        cb.commit()
        presented += 1
    }

    // MARK: - المراحل

    private func drawProbe(_ view: MTKView, _ probe: CAProbe, sbsAllowed: Bool) {
        let key = "\(probe)|\(view.drawableSize)"
        guard key != lastProbeKey else { return }
        guard let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return }
        let out = drawable.texture
        let W = Float(out.width), H = Float(out.height)
        let sbs = sbsAllowed && W / H > 3.0
        let eyeW = sbs ? W / 2 : W
        var p = ProbeParams(eyeSize: SIMD2(eyeW, H),
                            point: SIMD2(Float(probe.x) * eyeW, Float(probe.y) * H),
                            refPoint: SIMD2(eyeW * 0.5, H * 0.5),
                            offset: Float(probe.offset),
                            spacing: max(12, H * 0.016),
                            halfLen: H * 0.055,
                            sigma: 0.75,
                            axis: UInt32(probe.axis),
                            channel: UInt32(probe.channel),
                            sbs: sbs ? 1 : 0)
        enc.setComputePipelineState(probePSO)
        enc.setTexture(out, index: 0)
        enc.setBytes(&p, length: MemoryLayout<ProbeParams>.stride, index: 0)
        dispatch(enc, probePSO, out.width, out.height)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
        lastProbeKey = key
        lastDrawKey = ""
    }

    private func encodeInterpolation(_ cb: MTLCommandBuffer, prev: MTLTexture, cur: MTLTexture, into mid: MTLTexture) {
        guard lumaTextures.count == 2, let motion = motionTex, let enc = cb.makeComputeCommandEncoder() else { return }
        let lw = lumaTextures[0].width, lh = lumaTextures[0].height

        enc.setComputePipelineState(lumaPSO)
        enc.setTexture(prev, index: 0); enc.setTexture(lumaTextures[0], index: 1)
        dispatch(enc, lumaPSO, lw, lh)
        enc.setTexture(cur, index: 0); enc.setTexture(lumaTextures[1], index: 1)
        dispatch(enc, lumaPSO, lw, lh)

        enc.setComputePipelineState(motionPSO)
        enc.setTexture(lumaTextures[0], index: 0)
        enc.setTexture(lumaTextures[1], index: 1)
        enc.setTexture(motion, index: 2)
        dispatch(enc, motionPSO, motion.width, motion.height, tg: 8)

        enc.setComputePipelineState(interpPSO)
        enc.setTexture(prev, index: 0)
        enc.setTexture(cur, index: 1)
        enc.setTexture(motion, index: 2)
        enc.setTexture(mid, index: 3)
        var scale = Float(srcW) / Float(lw)
        enc.setBytes(&scale, length: MemoryLayout<Float>.size, index: 0)
        dispatch(enc, interpPSO, srcW, srcH)
        enc.endEncoding()
    }

    private func encodeUpscale(_ cb: MTLCommandBuffer, input: MTLTexture, outW: Int, outH: Int) -> MTLTexture? {
        let key = "\(input.width)x\(input.height)>\(outW)x\(outH)"
        if key != scalerKey {
            scalerKey = key
            scaler = nil; scalerOut = nil
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = input.width
            d.inputHeight = input.height
            d.outputWidth = outW
            d.outputHeight = outH
            d.colorTextureFormat = input.pixelFormat
            d.outputTextureFormat = .bgra8Unorm
            d.colorProcessingMode = .perceptual
            guard let sc = d.makeSpatialScaler(device: device) else { return nil }
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: outW, height: outH, mipmapped: false)
            td.usage = sc.outputTextureUsage.union(.shaderRead)
            td.storageMode = .private
            scalerOut = device.makeTexture(descriptor: td)
            scaler = sc
        }
        guard let sc = scaler, let outTex = scalerOut else { return nil }
        sc.colorTexture = input
        sc.outputTexture = outTex
        sc.inputContentWidth = input.width
        sc.inputContentHeight = input.height
        sc.encode(commandBuffer: cb)
        return outTex
    }

    // MARK: - أدوات

    private func allocate(w: Int, h: Int) {
        srcW = w; srcH = h
        framesCopied = 0
        showRealNext = false
        scalerKey = ""
        func tex(_ fmt: MTLPixelFormat, _ tw: Int, _ th: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(tw, 1), height: max(th, 1), mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        srcTextures = [tex(.bgra8Unorm, w, h), tex(.bgra8Unorm, w, h)].compactMap { $0 }
        midTex = tex(.bgra8Unorm, w, h)
        let lw = max(w / 4, 8), lh = max(h / 4, 8)
        lumaTextures = [tex(.r16Float, lw, lh), tex(.r16Float, lw, lh)].compactMap { $0 }
        motionTex = tex(.rgba16Float, (lw + 7) / 8, (lh + 7) / 8)
    }

    private func makeTexture(_ pb: CVPixelBuffer, _ ref: inout CVMetalTexture?) -> MTLTexture? {
        guard let cache = textureCache else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, w, h, 0, &ref)
        guard status == kCVReturnSuccess, let cvTex = ref else { return nil }
        return CVMetalTextureGetTexture(cvTex)
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, _ w: Int, _ h: Int, tg: Int = 16) {
        let side = min(tg, Int(Double(pso.maxTotalThreadsPerThreadgroup).squareRoot()))
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: side, height: side, depth: 1))
    }

    private func updateStats() {
        let now = CACurrentMediaTime()
        let dt = now - lastStatTime
        guard dt >= 1 else { return }
        lock.lock()
        let rec = receivedCount; receivedCount = 0
        let ai = aiFramesSeen > 0; aiFramesSeen = 0
        let aiUp = aiUpscaleSeen > 0; aiUpscaleSeen = 0
        let gpu = gpuSamples > 0 ? gpuAccum / Double(gpuSamples) : 0
        gpuAccum = 0; gpuSamples = 0
        lock.unlock()
        let stats = RenderStats(displayFPS: Double(presented) / dt,
                                sourceFPS: Double(rec) / dt,
                                inputSize: CGSize(width: srcW, height: srcH),
                                outputSize: lastOutput,
                                renderSize: lastRender,
                                gpuMs: gpu,
                                isExternal: isExternal,
                                frameGenActive: frameGenActive || ai,
                                upscaleActive: upscaleActive,
                                aiFrameGen: ai,
                                aiUpscale: aiUp)
        presented = 0
        lastStatTime = now
        StreamEngine.shared.report(stats)
    }
}
