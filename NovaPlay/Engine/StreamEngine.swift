import Foundation
import CoreVideo
import Translation

/// مصدر صورة: مشهد تجريبي، فيديو، أو (لاحقًا) بث البلايستيشن.
protocol StreamSource: AnyObject {
    var name: String { get }
    var onFrame: ((CVPixelBuffer) -> Void)? { get set }
    func start()
    func stop()
    func setDucked(_ ducked: Bool)
}

/// القلب: يوزّع الفريمات على شاشات الرسم، ويشغّل الترجمة والدبلجة.
final class StreamEngine: ObservableObject {
    static let shared = StreamEngine()

    @Published private(set) var isRunning = false
    @Published private(set) var sourceName = ""
    @Published private(set) var stats = RenderStats()
    @Published private(set) var originalLine = ""
    @Published private(set) var arabicLine = ""
    @Published private(set) var translationStatus = ""
    @Published var calibrationMode = false {
        didSet { calibrationMode ? startCalibration() : stopCalibration() }
    }

    private(set) var source: StreamSource?
    private let renderersLock = NSLock()
    private let renderers = NSHashTable<Renderer>.weakObjects()

    let ocr = SubtitleReader()
    let dubber = ArabicDubber()

    private let cacheLock = NSLock()
    private var cache: [String: String] = [:]
    private var calibrationTimer: DispatchSourceTimer?
    private lazy var calibrationFrame: CVPixelBuffer? = CalibrationPattern.make(width: 1920, height: 1080)

    private init() {
        dubber.onSpeakingChanged = { [weak self] speaking in
            self?.source?.setDucked(speaking)
        }
    }

    // MARK: - الشاشات

    func attach(_ r: Renderer) {
        renderersLock.lock(); renderers.add(r); renderersLock.unlock()
    }

    func detach(_ r: Renderer) {
        renderersLock.lock(); renderers.remove(r); renderersLock.unlock()
    }

    private func broadcast(_ pb: CVPixelBuffer) {
        renderersLock.lock()
        let list = renderers.allObjects
        renderersLock.unlock()
        for r in list { r.enqueue(pb) }
    }

    func report(_ s: RenderStats) {
        // نعرض إحصائيات النظارة إن كانت متصلة، وإلا شاشة الآيفون
        DispatchQueue.main.async {
            if s.isExternal || SystemMonitor.shared.externalDisplay == nil { self.stats = s }
        }
    }

    // MARK: - التشغيل

    func start(_ src: StreamSource) {
        stop()
        source = src
        src.onFrame = { [weak self] pb in self?.handle(pb) }
        src.start()
        sourceName = src.name
        isRunning = true
    }

    func stop() {
        source?.stop()
        source = nil
        isRunning = false
        originalLine = ""
        arabicLine = ""
        dubber.stop()
    }

    private func handle(_ pb: CVPixelBuffer) {
        if calibrationMode { return }
        broadcast(pb)
        let s = AppSettings.shared.current
        if s.translate || s.dub {
            ocr.process(pb, bottomOnly: s.subtitleBottomOnly)
        }
    }

    // MARK: - الترجمة (على الجهاز عبر إطار Translation من آبل)

    func runTranslation(_ session: TranslationSession) async {
        await MainActor.run { self.translationStatus = "جارٍ تجهيز الترجمة العربية…" }
        do {
            try await session.prepareTranslation()
            await MainActor.run { self.translationStatus = "" }
        } catch {
            await MainActor.run { self.translationStatus = "لازم تنزيل اللغة العربية للترجمة" }
        }

        let stream = ocr.makeStream()
        for await text in stream {
            if Task.isCancelled { break }
            if text.isEmpty {
                await MainActor.run { self.originalLine = ""; self.arabicLine = "" }
                continue
            }
            var translated = cached(text)
            if translated == nil {
                if let response = try? await session.translate(text) {
                    translated = response.targetText
                    store(text, response.targetText)
                }
            }
            guard let arabic = translated else { continue }
            await MainActor.run {
                self.originalLine = text
                self.arabicLine = arabic
                if AppSettings.shared.value.dub { self.dubber.speak(arabic) }
            }
        }
    }

    private func cached(_ k: String) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[k]
    }

    private func store(_ k: String, _ v: String) {
        cacheLock.lock()
        if cache.count > 500 { cache.removeAll() }
        cache[k] = v
        cacheLock.unlock()
    }

    // MARK: - شبكة المعايرة للنظارة

    private func startCalibration() {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(50))
        t.setEventHandler { [weak self] in
            guard let self, let frame = self.calibrationFrame else { return }
            self.broadcast(frame)
        }
        t.resume()
        calibrationTimer = t
    }

    private func stopCalibration() {
        calibrationTimer?.cancel()
        calibrationTimer = nil
    }
}
