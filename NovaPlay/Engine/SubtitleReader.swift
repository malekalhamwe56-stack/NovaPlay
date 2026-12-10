import Foundation
import Vision
import CoreVideo
import CoreImage
import SwiftUI

/// سطر مقروء من الشاشة، ومكانه بنسب من صورة اللعبة (الأصل أعلى اليسار).
struct OCRLine: Equatable {
    var text: String
    var box: CGRect
}

struct RGB: Equatable {
    var r: Double, g: Double, b: Double
    var lum: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var color: Color { Color(red: r, green: g, blue: b) }
    static let white = RGB(r: 1, g: 1, b: 1)
    static let black = RGB(r: 0, g: 0, b: 0)
}

/// ألوان النص الأصلي: لون الخط، ولون الخلفية حوله، وهل الخلفية سادة (مربع/قائمة) أم مشهد اللعبة.
struct TextStyle: Equatable {
    var text: RGB
    var bg: RGB
    var solid: Bool
    static let fallback = TextStyle(text: .white, bg: RGB(r: 0.06, g: 0.06, b: 0.06), solid: false)
}

enum BlockAlign: Equatable { case left, center, right }

/// فقرة: أسطر متتالية بنفس الشكل (جملة حوار على سطرين، أو عنصر قائمة).
struct OCRBlock: Equatable {
    var lines: [OCRLine]
    var box: CGRect
    var align: BlockAlign
    var lineHeight: CGFloat
    var style: TextStyle
    var text: String { lines.map(\.text).joined(separator: " ") }
}

/// قراءة ثابتة من منطقة واحدة، جاهزة للترجمة. فاضية = النص اختفى.
struct ZoneRead: Equatable {
    var kind: ZoneKind
    var blocks: [OCRBlock]
    var isEmpty: Bool { blocks.isEmpty }
    var text: String { blocks.map(\.text).joined(separator: "\n") }
}

/// توقيت الحوار من الإعدادات: كم مرة نقرأ، ومتى تطلع الترجمة وكم تبقى.
struct SubtitleTiming: Equatable {
    var rate: Double = 30          // قراءات بالثانية لمنطقة الحوار
    var appearDelay: Double = 0.1  // كم ثانية يثبت النص قبل ما تطلع ترجمته (0 = فوري)
    var minShow: Double = 1.2      // أقل مدة تبقى فيها الترجمة
    var hold: Double = 0.7         // كم تبقى بعد ما يختفي النص الأصلي
}

/// يقرأ النص الإنجليزي من صورة اللعبة (OCR على الجهاز).
/// الحوار له طابور لحاله: قراءة سريعة لحد 30 مرة بالثانية تكشف ظهور النص وتغيّره واختفاءه،
/// وقراءة دقيقة لنفس الصورة فقط لما يتغيّر النص (هي اللي تنترجم). باقي المناطق أبطأ وعلى طابور تاني.
final class SubtitleReader {
    private let queue = DispatchQueue(label: "nova.ocr", qos: .userInitiated)             // المناطق التانية والمعاينة
    private let subQueue = DispatchQueue(label: "nova.ocr.subs", qos: .userInteractive)   // الحوار
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var busy = false
    private var busySubs = false
    private var lastRun: [ZoneKind: CFAbsoluteTime] = [:]
    private var lastPreview: CFAbsoluteTime = 0
    private var state: [ZoneKind: ZoneState] = [:]
    private var subs = SubsState()
    private var readTimes: [CFAbsoluteTime] = []
    private var continuation: AsyncStream<ZoneRead>.Continuation?

    private struct ZoneState {
        var candidate = ""
        var emitted = ""
        var emittedBox: CGRect = .zero
        var empty = 0
    }

    private struct SubsState {
        // آخر قراءة دقيقة، والقراءة السريعة اللي رافقتها (للمقارنة)
        var anchorSig = ""
        var anchorBlocks: [OCRBlock] = []
        var anchorAt: CFAbsoluteTime = 0
        // النص المرشّح والمعروض
        var candidate = ""
        var candidateSince: CFAbsoluteTime = 0
        var emitted = ""
        var emittedBox: CGRect = .zero
        var emittedAt: CFAbsoluteTime = 0
        var emptySince: CFAbsoluteTime = 0   // 0 = في نص ظاهر
    }

    private enum Job {
        case zone(ReadZone, exclude: [NormRect])
        case preview
    }

    /// كلمات تساعد القارئ (أسماء الشخصيات) حتى لا «يصححها» لكلمات إنجليزية.
    var customWords: [String] {
        get { lock.lock(); defer { lock.unlock() }; return _customWords }
        set { lock.lock(); _customWords = Array(newValue.prefix(200)); lock.unlock() }
    }
    private var _customWords: [String] = []

    /// معاينة مباشرة لكل قراءة (لشاشة تحديد المناطق).
    var onPreview: (([OCRLine]) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onPreview }
        set { lock.lock(); _onPreview = newValue; lock.unlock() }
    }
    private var _onPreview: (([OCRLine]) -> Void)?

    /// يرجع true إذا كل نص الفقرة انترجم قبل (فيظهر من أول قراءة).
    var isKnown: ((OCRBlock) -> Bool)? {
        get { lock.lock(); defer { lock.unlock() }; return _isKnown }
        set { lock.lock(); _isKnown = newValue; lock.unlock() }
    }
    private var _isKnown: ((OCRBlock) -> Bool)?

    /// كم مرة انقرأت منطقة الحوار فعليًا بآخر ثانية.
    var measuredRate: Int {
        lock.lock(); defer { lock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        return readTimes.filter { now - $0 <= 1 }.count
    }

    func makeStream() -> AsyncStream<ZoneRead> {
        let (stream, cont) = AsyncStream<ZoneRead>.makeStream(bufferingPolicy: .bufferingNewest(8))
        lock.lock()
        continuation?.finish()
        continuation = cont
        state = [:]
        subs = SubsState()
        lock.unlock()
        return stream
    }

    func process(_ pb: CVPixelBuffer, layout: ZoneLayout, screenText: Bool, timing: SubtitleTiming = SubtitleTiming()) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let words = _customWords
        let streaming = continuation != nil

        // ١) الحوار: على طابوره، بالسرعة المختارة (السماحية 15% حتى ما نفوّت إطار)
        if streaming, !busySubs, let z = layout.zones.first(where: { $0.kind == .subtitles && $0.enabled }) {
            let interval = 1 / min(max(timing.rate, 1), 30)
            if now - (lastRun[.subtitles] ?? 0) >= interval * 0.85 {
                lastRun[.subtitles] = now
                busySubs = true
                subQueue.async { [weak self] in self?.readSubtitles(pb, zone: z, timing: timing, words: words) }
            }
        }

        // ٢) المعاينة وباقي المناطق: واحدة كل مرة، الأكثر تأخرًا عن موعدها
        guard !busy else { lock.unlock(); return }
        var job: Job?
        if _onPreview != nil && now - lastPreview > 0.4 {
            job = .preview
            lastPreview = now
        } else if streaming && screenText {
            var best: (zone: ReadZone, late: Double)?
            for z in layout.zones where z.enabled && z.kind != .subtitles {
                let late = now - (lastRun[z.kind] ?? 0) - z.kind.interval
                guard late >= 0 else { continue }
                if late > (best?.late ?? -1) { best = (z, late) }
            }
            if let z = best?.zone {
                let others = layout.zones
                    .filter { $0.enabled && $0.kind != z.kind && $0.kind != .screen }
                    .flatMap(\.rects)
                job = .zone(z, exclude: z.kind == .screen ? others : [])
                lastRun[z.kind] = now
            }
        }
        guard let job else { lock.unlock(); return }
        busy = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            switch job {
            case .preview:
                let lines = self.recognize(pb, region: .full, minHeight: 0.011, words: words)
                self.lock.lock()
                let preview = self._onPreview
                self.busy = false
                self.lock.unlock()
                preview?(lines)
            case .zone(let zone, let exclude):
                var lines: [OCRLine] = []
                for r in zone.rects {
                    lines += self.recognize(pb, region: r, minHeight: zone.kind.minTextHeight, words: words)
                }
                if !exclude.isEmpty {
                    lines.removeAll { l in exclude.contains { $0.contains(CGPoint(x: l.box.midX, y: l.box.midY)) } }
                }
                let blocks = Self.group(Self.uiLines(lines, kind: zone.kind), kind: zone.kind)
                    .map { self.makeBlock($0, kind: zone.kind, pb: pb) }
                self.lock.lock()
                let known = self._isKnown
                self.handle(zone.kind, blocks, known: known)
                self.busy = false
                self.lock.unlock()
            }
        }
    }

    // MARK: - الحوار

    private func readSubtitles(_ pb: CVPixelBuffer, zone: ReadZone, timing: SubtitleTiming, words: [String]) {
        let now = CFAbsoluteTimeGetCurrent()
        // قراءة سريعة: في نص؟ وهل هو نفس آخر نص قريناه بدقة؟
        var fast: [OCRLine] = []
        for r in zone.rects {
            fast += recognize(pb, region: r, minHeight: zone.kind.minTextHeight, words: [], fast: true)
        }
        fast = Self.uiLines(fast, kind: .subtitles)
        let sig = Self.normalize(fast.map(\.text).joined(separator: " "))

        lock.lock()
        let anchor = subs.anchorSig, anchorAt = subs.anchorAt, anchorBlocks = subs.anchorBlocks
        lock.unlock()

        var blocks: [OCRBlock]
        var newAnchor = false
        if sig.count < 2 {
            blocks = []
        } else {
            let sim = anchor.isEmpty ? 0 : Self.similarity(sig, anchor)
            let sameLength = abs(sig.count - anchor.count) < 4
            let fresh = now - anchorAt < 1.0
            if sim >= 0.9 && sameLength && (fresh || sim >= 0.98) {
                blocks = anchorBlocks
            } else {
                // نص جديد أو تغيّر: قراءة دقيقة لنفس الصورة، هي اللي تنترجم
                var lines: [OCRLine] = []
                for r in zone.rects {
                    lines += recognize(pb, region: r, minHeight: zone.kind.minTextHeight, words: words)
                }
                blocks = Self.group(Self.uiLines(lines, kind: .subtitles), kind: .subtitles)
                    .map { makeBlock($0, kind: .subtitles, pb: pb) }
                    .filter(Self.looksLikeSubtitle)
                newAnchor = true
            }
        }

        lock.lock()
        if sig.count < 2 {
            subs.anchorSig = ""; subs.anchorBlocks = []; subs.anchorAt = 0
        } else if newAnchor {
            subs.anchorSig = sig; subs.anchorBlocks = blocks; subs.anchorAt = now
        }
        handleSubs(blocks, now: now, timing: timing, known: _isKnown)
        readTimes.append(now)
        if readTimes.count > 40 { readTimes.removeFirst(readTimes.count - 40) }
        busySubs = false
        lock.unlock()
    }

    /// يُستدعى والقفل مأخوذ. التوقيت بالثواني، مش بعدد القراءات، فما يتأثر بسرعة القراءة.
    private func handleSubs(_ blocks: [OCRBlock], now: CFAbsoluteTime, timing: SubtitleTiming, known: ((OCRBlock) -> Bool)?) {
        let n = Self.normalize(blocks.map(\.text).joined(separator: " "))
        if n.count < 2 {
            if subs.emptySince == 0 { subs.emptySince = now }
            subs.candidate = ""
            // حد أدنى صغير حتى ما ترمش الترجمة إذا فاتت قراءة وحدة
            if !subs.emitted.isEmpty,
               now - subs.emptySince >= max(timing.hold, 0.15),
               now - subs.emittedAt >= timing.minShow {
                subs.emitted = ""
                subs.emittedBox = .zero
                continuation?.yield(ZoneRead(kind: .subtitles, blocks: []))
            }
            return
        }
        subs.emptySince = 0
        if n != subs.candidate {
            subs.candidate = n
            subs.candidateSince = now
        }
        let isKnown = known.map { k in blocks.allSatisfy(k) } ?? false
        guard isKnown || now - subs.candidateSince >= timing.appearDelay else { return }
        let box = blocks.dropFirst().reduce(blocks[0].box) { $0.union($1.box) }
        let moved = abs(box.midX - subs.emittedBox.midX) + abs(box.midY - subs.emittedBox.midY) > 0.02
        if n != subs.emitted || moved {
            subs.emitted = n
            subs.emittedBox = box
            subs.emittedAt = now
            continuation?.yield(ZoneRead(kind: .subtitles, blocks: blocks))
        }
    }

    // MARK: - نص الواجهة فقط (مش كتابات من عالم اللعبة)

    /// يشيل الأسطر يلي شكلها كتابة من داخل اللعبة (لوحة سيارة، لافتة، أرقام) ويخلي نص الواجهة:
    /// - لازم الحروف تكون أغلب السطر (مش «A55 * GRL» أو «02-21»).
    /// - بالحوار: كلمة كبيرة لحالها («LEONIDA») أو كلمة وحدة بلا ترقيم («Grouler») ما بتنقرا،
    ///   إلا إذا كانت تكملة سطر حوار مقبول فوقها أو تحتها بنفس الحجم.
    static func uiLines(_ lines: [OCRLine], kind: ZoneKind) -> [OCRLine] {
        func letterShare(_ t: String) -> (letters: Int, share: Double) {
            let chars = t.filter { !$0.isWhitespace }
            let letters = chars.filter(\.isLetter).count
            return (letters, chars.isEmpty ? 0 : Double(letters) / Double(chars.count))
        }
        let readable = lines.filter { l in
            let (n, share) = letterShare(l.text)
            return n >= 2 && share >= 0.6
        }
        guard kind == .subtitles else { return readable }

        func words(_ t: String) -> Int { t.split(whereSeparator: \.isWhitespace).count }
        func strong(_ l: OCRLine) -> Bool {
            let t = l.text
            let hasLower = t.contains(where: \.isLowercase)
            let w = words(t)
            let punct = t.last.map { ".?!…,:;-\"'".contains($0) } ?? false   // «Yeah.» أو «What?»
            if !hasLower && w < 3 && !punct { return false }        // LEONIDA, GRL، كتابة لافتة
            return w >= 2 || punct
        }
        let sure = readable.filter(strong)
        guard !sure.isEmpty else { return [] }
        // كلمة وحدة مقبولة إذا كانت ملزوقة بسطر حوار مقبول (نفس الحجم وتحته أو فوقه مباشرة)
        return readable.filter { l in
            if sure.contains(l) { return true }
            guard l.text.contains(where: \.isLowercase) else { return false }
            return sure.contains { s in
                let h = max(s.box.height, l.box.height)
                let gap = max(l.box.minY - s.box.maxY, s.box.minY - l.box.maxY)
                return abs(s.box.height - l.box.height) < h * 0.3 && gap < h * 0.8
            }
        }
    }

    /// الحوار بكل الألعاب تقريبًا خط فاتح (أبيض/أصفر) فوق خلفية أغمق.
    /// كتابة غامقة على خلفية فاتحة (لوحة سيارة، لافتة بيضا) مش حوار.
    static func looksLikeSubtitle(_ b: OCRBlock) -> Bool {
        b.style.text.lum + 0.06 >= b.style.bg.lum
    }

    /// تشابه نصين (أزواج الحروف، 0…1): القراءة السريعة تغلط بحرف أو حرفين بين صورة وصورة.
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let x = Array(a), y = Array(b)
        guard x.count > 1, y.count > 1 else { return 0 }
        var pairs: [String: Int] = [:]
        for i in 0..<(x.count - 1) { pairs[String([x[i], x[i + 1]]), default: 0] += 1 }
        var common = 0
        for i in 0..<(y.count - 1) {
            let k = String([y[i], y[i + 1]])
            if let c = pairs[k], c > 0 { common += 1; pairs[k] = c - 1 }
        }
        return Double(2 * common) / Double(x.count + y.count - 2)
    }

    /// يُستدعى والقفل مأخوذ.
    private func handle(_ kind: ZoneKind, _ blocks: [OCRBlock], known: ((OCRBlock) -> Bool)?) {
        var st = state[kind] ?? ZoneState()
        let n = Self.normalize(blocks.map(\.text).joined(separator: " "))
        if n.count < 2 {
            st.empty += 1
            // المناطق التانية (الحوار له handleSubs): تختفي بعد قراءتين فاضيتين
            if st.empty == (kind == .subtitles ? 5 : 2), !st.emitted.isEmpty {
                st.emitted = ""
                st.emittedBox = .zero
                continuation?.yield(ZoneRead(kind: kind, blocks: []))
            }
            st.candidate = ""
        } else {
            st.empty = 0
            let stable = n == st.candidate
            let instant = !stable && (known.map { k in blocks.allSatisfy(k) } ?? false)
            if stable || instant {
                let box = blocks.dropFirst().reduce(blocks[0].box) { $0.union($1.box) }
                let moved = abs(box.midX - st.emittedBox.midX) + abs(box.midY - st.emittedBox.midY) > 0.02
                if n != st.emitted || moved {
                    st.emitted = n
                    st.emittedBox = box
                    continuation?.yield(ZoneRead(kind: kind, blocks: blocks))
                }
            }
            st.candidate = n
        }
        state[kind] = st
    }

    // MARK: - القراءة

    /// نقص المنطقة من الصورة ونقرأها، ثم نرجع أماكن الأسطر بنسب من الصورة كاملة.
    private func recognize(_ pb: CVPixelBuffer, region raw: NormRect, minHeight: Double, words: [String], fast: Bool = false) -> [OCRLine] {
        let r = raw.clampedLoose()
        let W = CGFloat(CVPixelBufferGetWidth(pb)), H = CGFloat(CVPixelBufferGetHeight(pb))
        // CIImage أصله أسفل اليسار، ومنطقتنا أصلها أعلى اليسار
        let crop = CGRect(x: r.x * W, y: (1 - r.y - r.h) * H, width: r.w * W, height: r.h * H).integral
        guard crop.width >= 8, crop.height >= 8 else { return [] }
        let image = CIImage(cvPixelBuffer: pb)
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = !fast
        if !words.isEmpty { request.customWords = words }
        request.minimumTextHeight = Float(min(0.5, minHeight / max(r.h, 0.03)))

        let handler = VNImageRequestHandler(ciImage: image, options: [.ciContext: ciContext])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { obs -> OCRLine? in
            guard let c = obs.topCandidates(1).first, c.confidence > (fast ? 0.3 : 0.45) else { return nil }
            let b = obs.boundingBox   // نسبة من المنطقة، أصلها أسفل اليسار
            let box = CGRect(x: r.x + b.minX * r.w,
                             y: r.y + (1 - b.maxY) * r.h,
                             width: b.width * r.w,
                             height: b.height * r.h)
            let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
            // رموز الأزرار لحالها (X، O، R1) مش نص
            guard t.count >= 2 || t.first?.isNumber == true else { return nil }
            return OCRLine(text: t, box: box)
        }
    }

    // MARK: - الفقرات

    /// يجمع الأسطر المتتالية بنفس الحجم وتحت بعضها في فقرة واحدة.
    static func group(_ lines: [OCRLine], kind: ZoneKind) -> [[OCRLine]] {
        let sorted = lines.sorted { $0.box.minY < $1.box.minY }
        var blocks: [[OCRLine]] = []
        for line in sorted {
            if var last = blocks.last, let prev = last.last {
                let h = max(prev.box.height, line.box.height)
                let gap = line.box.minY - prev.box.maxY
                let ratio = max(prev.box.height, line.box.height) / max(min(prev.box.height, line.box.height), 0.001)
                let overlapX = line.box.minX < prev.box.maxX && line.box.maxX > prev.box.minX
                // الحوار يتجمع دائمًا. باقي المناطق: نجمع بس الجمل الطويلة المكسورة على سطرين،
                // وعناصر القوائم القصيرة (Map / Game / Store) بتضل منفصلة
                let wraps = prev.text.split(separator: " ").count >= 4 || line.text.first?.isLowercase == true
                let joinable = kind == .subtitles || ((kind == .messages || kind == .hints || kind == .phone) && wraps)
                if joinable, gap < h * 0.9, ratio < 1.6, overlapX {
                    last.append(line)
                    blocks[blocks.count - 1] = last
                    continue
                }
            }
            blocks.append([line])
        }
        return blocks
    }

    private func makeBlock(_ lines: [OCRLine], kind: ZoneKind, pb: CVPixelBuffer) -> OCRBlock {
        let box = lines.dropFirst().reduce(lines[0].box) { $0.union($1.box) }
        let lh = lines.map(\.box.height).reduce(0, +) / CGFloat(lines.count)
        let align: BlockAlign
        if lines.count >= 2 {
            func spread(_ f: (CGRect) -> CGFloat) -> CGFloat {
                let v = lines.map { f($0.box) }
                return (v.max() ?? 0) - (v.min() ?? 0)
            }
            let l = spread(\.minX), c = spread(\.midX), r = spread(\.maxX)
            align = c <= l && c <= r ? .center : (l <= r ? .left : .right)
        } else if kind == .subtitles || kind == .objective {
            align = .center
        } else {
            align = box.midX < 0.42 ? .left : (box.midX > 0.58 ? .right : .center)
        }
        let style = Self.sampleStyle(box: box, lineHeight: lh, pb: pb)
        return OCRBlock(lines: lines, box: box, align: align, lineHeight: lh, style: style)
    }

    // MARK: - الألوان

    /// يلقط لون الخط (أقوى بكسلات النص) ولون الخلفية (حلقة حول النص) من صورة اللعبة نفسها.
    static func sampleStyle(box: CGRect, lineHeight: CGFloat, pb: CVPixelBuffer) -> TextStyle {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return .fallback }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return .fallback }
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        func px(_ x: Int, _ y: Int) -> RGB {
            let o = min(max(y, 0), H - 1) * bpr + min(max(x, 0), W - 1) * 4
            return RGB(r: Double(p[o + 2]) / 255, g: Double(p[o + 1]) / 255, b: Double(p[o]) / 255)
        }
        let x0 = Int(box.minX * CGFloat(W)), x1 = Int(box.maxX * CGFloat(W))
        let y0 = Int(box.minY * CGFloat(H)), y1 = Int(box.maxY * CGFloat(H))
        guard x1 > x0 + 2, y1 > y0 + 2 else { return .fallback }
        let lhPx = max(4, Int(lineHeight * CGFloat(H)))

        var inside: [RGB] = []
        let sx = max(1, (x1 - x0) / 64), sy = max(1, (y1 - y0) / 14)
        for y in stride(from: y0, to: y1, by: sy) {
            for x in stride(from: x0, to: x1, by: sx) { inside.append(px(x, y)) }
        }

        var ring: [RGB] = []
        let padY = max(3, Int(Double(lhPx) * 0.45)), padX = max(4, Int(Double(lhPx) * 0.8))
        let rx0 = max(0, x0 - padX), rx1 = min(W - 1, x1 + padX)
        let ry0 = max(0, y0 - padY), ry1 = min(H - 1, y1 + padY)
        let rsx = max(1, (rx1 - rx0) / 48), rsy = max(1, (ry1 - ry0) / 16)
        for y in stride(from: ry0, through: ry1, by: rsy) {
            for x in stride(from: rx0, through: rx1, by: rsx) {
                if x >= x0 && x < x1 && y >= y0 && y < y1 { continue }
                ring.append(px(x, y))
            }
        }
        guard !inside.isEmpty, !ring.isEmpty else { return .fallback }

        func mean(_ a: [RGB]) -> RGB {
            let n = Double(max(a.count, 1))
            return RGB(r: a.reduce(0) { $0 + $1.r } / n, g: a.reduce(0) { $0 + $1.g } / n, b: a.reduce(0) { $0 + $1.b } / n)
        }
        // الخلفية: نتجاهل أيقونات وخطوط فاصلة حوالين النص (بعيدة عن الوسيط)
        let sortedLum = ring.map(\.lum).sorted()
        let median = sortedLum[sortedLum.count / 2]
        let kept = ring.filter { abs($0.lum - median) < 0.2 }
        let ringMean = mean(kept.isEmpty ? ring : kept)
        let ringLum = (kept.isEmpty ? ring : kept).map(\.lum)
        let rl = ringLum.reduce(0, +) / Double(ringLum.count)
        let ringStd = (ringLum.reduce(0) { $0 + ($1 - rl) * ($1 - rl) } / Double(ringLum.count)).squareRoot()
        let solid = Double(kept.count) >= 0.7 * Double(ring.count) && ringStd < 0.06

        // تقسيم بكسلات النص لمجموعتين (فاتح وغامق)
        var lo = inside.map(\.lum).min() ?? 0, hi = inside.map(\.lum).max() ?? 1
        if hi - lo < 0.12 {
            return TextStyle(text: ringMean.lum > 0.5 ? .black : .white, bg: ringMean, solid: solid)
        }
        var dark: [RGB] = [], bright: [RGB] = []
        for _ in 0..<6 {
            dark.removeAll(keepingCapacity: true); bright.removeAll(keepingCapacity: true)
            for c in inside {
                if abs(c.lum - lo) <= abs(c.lum - hi) { dark.append(c) } else { bright.append(c) }
            }
            if !dark.isEmpty { lo = dark.map(\.lum).reduce(0, +) / Double(dark.count) }
            if !bright.isEmpty { hi = bright.map(\.lum).reduce(0, +) / Double(bright.count) }
        }
        // النص هو المجموعة الأبعد عن لون الخلفية حوله
        let textIsBright = abs(hi - rl) > abs(lo - rl)
        var textPix = textIsBright ? bright : dark
        let bgPix = textIsBright ? dark : bright
        textPix.sort { textIsBright ? $0.lum > $1.lum : $0.lum < $1.lum }
        var text = mean(Array(textPix.prefix(max(1, textPix.count / 2))))
        var bg = ringMean
        if !solid && !bgPix.isEmpty {
            let m = mean(bgPix)
            bg = RGB(r: (m.r + ringMean.r) / 2, g: (m.g + ringMean.g) / 2, b: (m.b + ringMean.b) / 2)
        }
        if abs(text.lum - bg.lum) < 0.3 {
            text = bg.lum > 0.5 ? .black : .white
        }
        // خلفية المشهد: نغمّقها/نفتّحها شوي لتبين الكتابة متل ظل الألعاب
        if !solid {
            let k = text.lum > 0.5 ? 0.55 : 1.0
            bg = RGB(r: bg.r * k, g: bg.g * k, b: bg.b * k)
        }
        return TextStyle(text: text, bg: bg, solid: solid)
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
