import Foundation
import Vision
import CoreVideo
import CoreImage

/// سطر مقروء من الشاشة، ومكانه بنسب من صورة اللعبة (الأصل أعلى اليسار).
struct OCRLine: Equatable {
    var text: String
    var box: CGRect
}

/// نص ثابت جاهز للترجمة: الأسطر بترتيبها، ومكانها كلها على الشاشة.
struct OCRResult: Equatable {
    var lines: [OCRLine]
    var text: String { lines.map(\.text).joined(separator: " ") }
    var box: CGRect {
        lines.dropFirst().reduce(lines.first?.box ?? .zero) { $0.union($1.box) }
    }
    static let empty = OCRResult(lines: [])
}

/// يقرأ النص الإنجليزي من صورة اللعبة (OCR على الجهاز) 4 مرات في الثانية، من المنطقة التي يحددها اللاعب،
/// وينتظر حتى يثبت السطر (لتجنب ترجمة نص ما زال يُكتب حرفًا حرفًا).
final class SubtitleReader {
    private let queue = DispatchQueue(label: "nova.ocr", qos: .userInitiated)
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var busy = false
    private var lastRun: CFAbsoluteTime = 0
    private var candidate = ""
    private var lastEmitted = ""
    private var emptyCount = 0
    private var continuation: AsyncStream<OCRResult>.Continuation?

    /// كلمات تساعد القارئ (أسماء الشخصيات) حتى لا «يصححها» لكلمات إنجليزية.
    var customWords: [String] {
        get { lock.lock(); defer { lock.unlock() }; return _customWords }
        set { lock.lock(); _customWords = Array(newValue.prefix(200)); lock.unlock() }
    }
    private var _customWords: [String] = []

    /// معاينة مباشرة لكل قراءة (لشاشة تحديد المنطقة).
    var onPreview: (([OCRLine]) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onPreview }
        set { lock.lock(); _onPreview = newValue; lock.unlock() }
    }
    private var _onPreview: (([OCRLine]) -> Void)?

    func makeStream() -> AsyncStream<OCRResult> {
        let (stream, cont) = AsyncStream<OCRResult>.makeStream(bufferingPolicy: .bufferingNewest(2))
        lock.lock()
        continuation?.finish()
        continuation = cont
        lastEmitted = ""
        lock.unlock()
        return stream
    }

    func process(_ pb: CVPixelBuffer, region: NormRect) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        guard !busy, now - lastRun > 0.25, continuation != nil || _onPreview != nil else { lock.unlock(); return }
        busy = true
        lastRun = now
        let words = _customWords
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            let lines = self.recognize(pb, region: region.clamped(), words: words)
            self.lock.lock()
            let preview = self._onPreview
            self.handle(lines)
            self.busy = false
            self.lock.unlock()
            preview?(lines)
        }
    }

    /// يُستدعى والقفل مأخوذ.
    private func handle(_ lines: [OCRLine]) {
        let text = lines.map(\.text).joined(separator: " ")
        if text.count < 3 {
            emptyCount += 1
            if emptyCount == 8, !lastEmitted.isEmpty {   // ~2 ثانية بلا نص => نخفي الترجمة
                lastEmitted = ""
                continuation?.yield(.empty)
            }
            candidate = ""
            return
        }
        emptyCount = 0
        let norm = Self.normalize(text)
        if norm == Self.normalize(candidate) {
            if norm != Self.normalize(lastEmitted) {
                lastEmitted = text
                continuation?.yield(OCRResult(lines: lines))
            }
        }
        candidate = text
    }

    /// نقص المنطقة المختارة من الصورة ونقرأها، ثم نرجع أماكن الأسطر بنسب من الصورة كاملة.
    private func recognize(_ pb: CVPixelBuffer, region r: NormRect, words: [String]) -> [OCRLine] {
        let W = CGFloat(CVPixelBufferGetWidth(pb)), H = CGFloat(CVPixelBufferGetHeight(pb))
        // CIImage أصله أسفل اليسار، ومنطقتنا أصلها أعلى اليسار
        let crop = CGRect(x: r.x * W, y: (1 - r.y - r.h) * H, width: r.w * W, height: r.h * H).integral
        let image = CIImage(cvPixelBuffer: pb)
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = true
        if !words.isEmpty { request.customWords = words }
        // أصغر نص ~1.6% من ارتفاع الصورة كاملة، مهما صغرت المنطقة
        request.minimumTextHeight = Float(min(0.5, 0.016 / max(r.h, 0.05)))

        let handler = VNImageRequestHandler(ciImage: image, options: [.ciContext: ciContext])
        do { try handler.perform([request]) } catch { return [] }
        let observations = (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }   // من الأعلى للأسفل
        return observations.compactMap { obs -> OCRLine? in
            guard let c = obs.topCandidates(1).first, c.confidence > 0.45 else { return nil }
            let b = obs.boundingBox   // نسبة من المنطقة، أصلها أسفل اليسار
            let box = CGRect(x: r.x + b.minX * r.w,
                             y: r.y + (1 - b.maxY) * r.h,
                             width: b.width * r.w,
                             height: b.height * r.h)
            let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : OCRLine(text: t, box: box)
        }
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
