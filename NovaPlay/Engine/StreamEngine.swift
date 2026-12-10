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
    /// مكان النص الإنجليزي الأصلي على الشاشة (نسبة من صورة اللعبة) لوضع «فوق النص الأصلي».
    @Published private(set) var originalBox: CGRect = .zero
    /// الترجمة بدون أسماء المتكلمين (للدبلجة).
    private(set) var spokenLine = ""
    /// قراءة مباشرة لشاشة تحديد المنطقة.
    @Published private(set) var ocrPreview: [OCRLine] = []
    var previewOCR = false {
        didSet {
            if previewOCR {
                ocr.onPreview = { [weak self] lines in
                    DispatchQueue.main.async { self?.ocrPreview = lines }
                }
            } else {
                ocr.onPreview = nil
                ocrPreview = []
            }
        }
    }
    /// منطقة قراءة مؤقتة (كل الشاشة) أثناء اختيار النص في المحرر.
    var ocrRegionOverride: NormRect? {
        get { probeLock.lock(); defer { probeLock.unlock() }; return _override }
        set { probeLock.lock(); _override = newValue; probeLock.unlock() }
    }
    private var _override: NormRect?
    /// خطوة معالج معايرة الألوان المعروضة على النظارة (يقرأها خيط الرسم).
    var caProbe: CAProbe? {
        get { probeLock.lock(); defer { probeLock.unlock() }; return _caProbe }
        set { probeLock.lock(); _caProbe = newValue; probeLock.unlock() }
    }
    private let probeLock = NSLock()
    private var _caProbe: CAProbe?
    @Published var calibrationMode = false {
        didSet { calibrationMode ? startCalibration() : stopCalibration() }
    }

    private(set) var source: StreamSource?
    private let renderersLock = NSLock()
    private let renderers = NSHashTable<Renderer>.weakObjects()

    let ocr = SubtitleReader()
    let dubber = ArabicDubber()

    private let cacheLock = NSLock()
    private var cache: [String: (String, String)] = [:]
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
        originalBox = .zero
        dubber.stop()
    }

    private func handle(_ pb: CVPixelBuffer) {
        if calibrationMode { return }
        broadcast(pb)
        let s = AppSettings.shared.current
        if s.translate || s.dub || previewOCR {
            ocr.process(pb, region: ocrRegionOverride ?? s.ocrRegion)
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
        for await item in stream {
            if Task.isCancelled { break }
            if item.lines.isEmpty {
                await MainActor.run { self.originalLine = ""; self.arabicLine = ""; self.originalBox = .zero }
                continue
            }
            let s = AppSettings.shared.current
            let (names, version) = await MainActor.run { () -> ([NameEntry], Int) in
                let g = NameGlossary.shared
                return (s.protectNames ? g.active : [], g.version)
            }
            ocr.customWords = names.map(\.original)

            let segments = NameDetector.segments(item.lines.map(\.text))
            if s.autoDetectNames {
                let found = NameDetector.candidates(segments)
                if !found.isEmpty { await MainActor.run { NameGlossary.shared.learn(found) } }
            }

            let key = "\(version)|\(s.protectNames)|" + item.text
            var result = cached(key)
            if result == nil {
                var shown: [String] = []
                var spoken: [String] = []
                for seg in segments {
                    guard let ar = await translate(seg.text, names: names, session: session) else { continue }
                    if let sp = seg.speaker {
                        let spAr = await MainActor.run { NameGlossary.shared.lookup(sp)?.arabic } ?? Transliterator.arabic(sp)
                        shown.append("\(spAr): \(ar)")
                    } else {
                        shown.append(ar)
                    }
                    spoken.append(ar)
                }
                if !shown.isEmpty {
                    result = (shown.joined(separator: "\n"), spoken.joined(separator: " "))
                    store(key, result!)
                }
            }
            guard let done = result else { continue }
            let (arabic, spokenText) = done
            let original = item.lines.map(\.text).joined(separator: "\n")
            await MainActor.run {
                self.originalLine = original
                self.arabicLine = arabic
                self.spokenLine = spokenText
                self.originalBox = item.box
                if AppSettings.shared.value.dub { self.dubber.speak(spokenText) }
            }
        }
    }

    /// يترجم جملة مع حماية أسماء الشخصيات. نص بحروف كبيرة كله يتحول لحالة جملة أولًا (ترجمته أدق).
    private func translate(_ raw: String, names: [NameEntry], session: TranslationSession) async -> String? {
        let text = Transliterator.isMostlyUppercase(raw) ? Transliterator.sentenceCase(raw) : raw
        if let shielded = NameShield.shield(text, names: names),
           let r = try? await session.translate(shielded.text),
           let restored = NameShield.restore(r.targetText, shielded) {
            return restored
        }
        guard let r = try? await session.translate(text) else { return nil }
        return NameShield.patchLatin(r.targetText, names: names)
    }

    private func cached(_ k: String) -> (String, String)? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[k]
    }

    private func store(_ k: String, _ v: (String, String)) {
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
