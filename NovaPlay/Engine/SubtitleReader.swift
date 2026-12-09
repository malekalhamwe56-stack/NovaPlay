import Foundation
import Vision
import CoreVideo

/// يقرأ النص الإنجليزي من صورة اللعبة (OCR على الجهاز) 4 مرات في الثانية،
/// وينتظر حتى يثبت السطر (لتجنب ترجمة نص ما زال يُكتب حرفًا حرفًا).
final class SubtitleReader {
    private let queue = DispatchQueue(label: "nova.ocr", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private var lastRun: CFAbsoluteTime = 0
    private var candidate = ""
    private var lastEmitted = ""
    private var emptyCount = 0
    private var continuation: AsyncStream<String>.Continuation?

    func makeStream() -> AsyncStream<String> {
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(2))
        lock.lock()
        continuation?.finish()
        continuation = cont
        lastEmitted = ""
        lock.unlock()
        return stream
    }

    func process(_ pb: CVPixelBuffer, bottomOnly: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        guard !busy, now - lastRun > 0.25, continuation != nil else { lock.unlock(); return }
        busy = true
        lastRun = now
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            let text = Self.recognize(pb, bottomOnly: bottomOnly)
            self.lock.lock()
            defer { self.busy = false; self.lock.unlock() }
            self.handle(text)
        }
    }

    /// يُستدعى والقفل مأخوذ.
    private func handle(_ text: String) {
        if text.count < 3 {
            emptyCount += 1
            if emptyCount == 8, !lastEmitted.isEmpty {   // ~2 ثانية بلا نص => نخفي الترجمة
                lastEmitted = ""
                continuation?.yield("")
            }
            candidate = ""
            return
        }
        emptyCount = 0
        let norm = Self.normalize(text)
        if norm == Self.normalize(candidate) {
            if norm != Self.normalize(lastEmitted) {
                lastEmitted = text
                continuation?.yield(text)
            }
        }
        candidate = text
    }

    private static func recognize(_ pb: CVPixelBuffer, bottomOnly: Bool) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.02
        if bottomOnly {
            // إحداثيات Vision تبدأ من أسفل الصورة
            request.regionOfInterest = CGRect(x: 0.05, y: 0.0, width: 0.9, height: 0.38)
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
        do { try handler.perform([request]) } catch { return "" }
        let observations = (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }   // من الأعلى للأسفل
        let lines = observations.compactMap { obs -> String? in
            guard let c = obs.topCandidates(1).first, c.confidence > 0.45 else { return nil }
            return c.string
        }
        return lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
