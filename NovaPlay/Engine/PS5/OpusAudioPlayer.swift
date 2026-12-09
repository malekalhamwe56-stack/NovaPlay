import AVFoundation
import AudioToolbox

/// يفك صوت Opus القادم من الجهاز ويشغّله بأقل تأخير ممكن.
final class OpusAudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var converter: AVAudioConverter?
    private var opusFormat: AVAudioFormat?
    private var pcmFormat: AVAudioFormat?
    private var frameSize: AVAudioFrameCount = 480
    private let lock = NSLock()
    private var queued = 0
    private let maxQueued = 6   // ~60ms: نتخلص من الزائد حتى لا يتأخر الصوت

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    func configure(channels: Int, rate: Double, frameSize: Int) {
        lock.lock(); defer { lock.unlock() }
        stopLocked()
        self.frameSize = AVAudioFrameCount(max(frameSize, 120))
        var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: UInt32(self.frameSize),
                                               mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
                                               mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &asbd),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                      channels: AVAudioChannelCount(channels), interleaved: false),
              let conv = AVAudioConverter(from: opus, to: pcm) else { return }
        opusFormat = opus
        pcmFormat = pcm
        converter = conv
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: pcm)
        do {
            try engine.start()
            player.play()
        } catch {
            PS5Library.log(1, "audio engine: \(error.localizedDescription)")
        }
    }

    func push(_ ptr: UnsafePointer<UInt8>, count: Int) {
        lock.lock()
        guard let converter, let opusFormat, let pcmFormat, count > 0 else { lock.unlock(); return }
        if queued >= maxQueued { lock.unlock(); return }
        lock.unlock()

        let compressed = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 1, maximumPacketSize: max(count, 1500))
        compressed.data.copyMemory(from: ptr, byteCount: count)
        compressed.byteLength = UInt32(count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                               mDataByteSize: UInt32(count))
        guard let out = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameSize) else { return }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed { inputStatus.pointee = .noDataNow; return nil }
            fed = true
            inputStatus.pointee = .haveData
            return compressed
        }
        guard status != .error, out.frameLength > 0 else { return }

        lock.lock(); queued += 1; lock.unlock()
        player.scheduleBuffer(out) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.queued -= 1; self.lock.unlock()
        }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        player.stop()
        engine.stop()
        if engine.attachedNodes.contains(player) { engine.detach(player) }
        converter = nil
        queued = 0
    }
}
