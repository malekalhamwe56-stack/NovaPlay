import AVFoundation
import AudioToolbox

/// يفك صوت Opus القادم من الجهاز ويشغّله بأقل تأخير ممكن.
///
/// قفلين منفصلين عمدًا: إيقاف AVAudioPlayerNode ينتظر انتهاء نداءات اكتمال المقاطع المجدولة،
/// فإن كان نداء الاكتمال يحتاج قفلًا يمسكه من يوقف المشغّل يتجمد التطبيق للأبد
/// (هذا ما كان يعلّق التطبيق عند إنهاء الجلسة ثم يغلقه النظام).
/// لذلك نداءات الاكتمال تلمس عدّادًا بقفله الخاص فقط، ولا أحد يمسك هذا القفل أثناء نداء AVAudioEngine.
final class OpusAudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()

    /// يحمي المحرك والمشغّل والمحوّل. لا تأخذه نداءات الاكتمال أبدًا.
    private let engineLock = NSLock()
    private var converter: AVAudioConverter?
    private var opusFormat: AVAudioFormat?
    private var pcmFormat: AVAudioFormat?
    private var frameSize: AVAudioFrameCount = 480
    private var running = false

    /// يحمي العدّاد فقط.
    private let countLock = NSLock()
    private var queued = 0
    private var generation = 0
    private let maxQueued = 6   // ~60ms: نتخلص من الزائد حتى لا يتأخر الصوت

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    func configure(channels: Int, rate: Double, frameSize: Int) {
        engineLock.lock(); defer { engineLock.unlock() }
        teardownLocked()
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
            running = true
        } catch {
            PS5Library.log(1, "audio engine: \(error.localizedDescription)")
        }
    }

    func push(_ ptr: UnsafePointer<UInt8>, count: Int) {
        guard count > 0 else { return }
        engineLock.lock(); defer { engineLock.unlock() }
        guard running, let converter, let opusFormat, let pcmFormat else { return }

        countLock.lock()
        let full = queued >= maxQueued
        countLock.unlock()
        if full { return }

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

        countLock.lock()
        queued += 1
        let gen = generation
        countLock.unlock()
        player.scheduleBuffer(out) { [weak self] in
            guard let self else { return }
            self.countLock.lock()
            if self.generation == gen { self.queued = max(0, self.queued - 1) }
            self.countLock.unlock()
        }
    }

    func stop() {
        engineLock.lock(); defer { engineLock.unlock() }
        teardownLocked()
    }

    /// يُستدعى والـ engineLock ممسوك، وcountLock غير ممسوك (نداءات الاكتمال قد تعمل أثناء player.stop()).
    private func teardownLocked() {
        running = false
        player.stop()
        engine.stop()
        if engine.attachedNodes.contains(player) { engine.detach(player) }
        converter = nil
        countLock.lock()
        queued = 0
        generation &+= 1
        countLock.unlock()
    }
}
