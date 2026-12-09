import AVFoundation

/// يلتقط صوتك من مايك الآيفون أو السماعة ويحوّله إلى 48kHz ستيريو int16 للدردشة الصوتية مع الجهاز.
/// يستخدم وضع voiceChat (إلغاء الصدى) حتى لا يسمع رفاقك صوت اللعبة من سماعة الآيفون.
final class MicCapture {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var running = false
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    /// onSamples يُستدعى على خيط الصوت بعينات ستيريو متداخلة.
    func start(onSamples: @escaping (UnsafePointer<Int16>, Int) -> Void, completion: @escaping (Bool) -> Void) {
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async {
                guard granted else { completion(false); return }
                completion(self.begin(onSamples))
            }
        }
    }

    private func begin(_ onSamples: @escaping (UnsafePointer<Int16>, Int) -> Void) -> Bool {
        guard !running else { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP, .mixWithOthers])
            try session.setPreferredIOBufferDuration(0.01)
            try session.setActive(true)
        } catch {
            return false
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let conv = AVAudioConverter(from: format, to: target) else { return false }
        converter = conv
        let target = self.target
        var stereo = [Int16](repeating: 0, count: 4096 * 2)

        input.installTap(onBus: 0, bufferSize: 480, format: format) { buffer, _ in
            let ratio = target.sampleRate / format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard err == nil, let mono = out.floatChannelData?[0] else { return }
            let n = min(Int(out.frameLength), stereo.count / 2)
            for i in 0..<n {
                let v = Int16(max(-1, min(1, mono[i])) * 32767)
                stereo[2 * i] = v
                stereo[2 * i + 1] = v
            }
            stereo.withUnsafeBufferPointer { p in onSamples(p.baseAddress!, n) }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return false
        }
        running = true
        return true
    }

    func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        // نرجع لوضع التشغيل العادي (أفضل جودة صوت للعبة)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }
}
