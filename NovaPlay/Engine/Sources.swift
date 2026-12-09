import Foundation
import AVFoundation
import CoreVideo
import UIKit
import QuartzCore
import CoreTransferable
import UniformTypeIdentifiers

// MARK: - أدوات مشتركة

enum PixelBufferPool {
    static func make(width: Int, height: Int) -> CVPixelBufferPool? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        return pool
    }

    /// يرسم داخل فريم بإحداثيات UIKit (الأصل أعلى اليسار).
    static func draw(into pb: CVPixelBuffer, _ body: (CGContext, CGSize) -> Void) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        body(ctx, CGSize(width: w, height: h))
        UIGraphicsPopContext()
    }
}

// MARK: - مشهد تجريبي 1080p / 60 فريم مع حوارات إنجليزية

/// مشهد أصلي متحرك (جبال بطبقات وحركة أفقية) لاختبار الترقية وتوليد الفريمات،
/// مع حوارات إنجليزية مكتوبة على الشاشة لاختبار الترجمة والدبلجة.
final class DemoSource: StreamSource {
    let name = "مشهد تجريبي 1080p · 60"
    var onFrame: ((CVPixelBuffer) -> Void)?

    private let queue = DispatchQueue(label: "nova.demo", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var frame = 0
    private let width = 1920, height = 1080

    private let lines = [
        "Laith: The bridge won't hold both of us. Go first, I'll cover you.",
        "Mira: Check the map. The signal is coming from the old tower.",
        "Laith: We have three minutes before the storm reaches the valley.",
        "Mira: Take the medkit. You will need it more than I do.",
        "Laith: Stay quiet. Something is moving behind those rocks.",
        "Mira: If we reach the gate before sunset, we can rest tonight."
    ]

    func start() {
        pool = PixelBufferPool.make(width: width, height: height)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.render() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func setDucked(_ ducked: Bool) {}

    private func render() {
        guard let pool else { return }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let pb = out else { return }
        let t = Double(frame) / 60
        let line = lines[Int(t / 4.5) % lines.count]
        PixelBufferPool.draw(into: pb) { ctx, size in
            Self.drawScene(ctx, size: size, t: t)
            Self.drawSubtitle(line, size: size)
        }
        frame += 1
        onFrame?(pb)
    }

    private static func drawScene(_ ctx: CGContext, size: CGSize, t: Double) {
        let space = CGColorSpaceCreateDeviceRGB()
        let sky = [UIColor(red: 0.10, green: 0.08, blue: 0.27, alpha: 1).cgColor,
                   UIColor(red: 0.23, green: 0.12, blue: 0.36, alpha: 1).cgColor,
                   UIColor(red: 0.76, green: 0.33, blue: 0.48, alpha: 1).cgColor,
                   UIColor(red: 0.95, green: 0.65, blue: 0.35, alpha: 1).cgColor] as CFArray
        if let g = CGGradient(colorsSpace: space, colors: sky, locations: [0, 0.4, 0.68, 0.8]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height * 0.8), options: [.drawsAfterEndLocation])
        }
        // الشمس
        ctx.setFillColor(UIColor(red: 1, green: 0.88, blue: 0.68, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: size.width * 0.58, y: size.height * 0.42, width: 150, height: 150))

        // طبقات جبال بسرعات مختلفة (حركة واضحة لاختبار توليد الفريمات)
        let layers: [(UIColor, CGFloat, CGFloat, Double)] = [
            (UIColor(red: 0.30, green: 0.15, blue: 0.38, alpha: 1), 0.55, 160, 40),
            (UIColor(red: 0.17, green: 0.09, blue: 0.25, alpha: 1), 0.66, 200, 110),
            (UIColor(red: 0.09, green: 0.05, blue: 0.14, alpha: 1), 0.78, 150, 260)
        ]
        for (i, layer) in layers.enumerated() {
            ctx.setFillColor(layer.0.cgColor)
            let offset = CGFloat((t * layer.3).truncatingRemainder(dividingBy: Double(size.width)))
            for copy in 0..<2 {
                let x0 = -offset + CGFloat(copy) * size.width
                let path = CGMutablePath()
                path.move(to: CGPoint(x: x0, y: size.height))
                let peaks = 7 + i * 2
                for p in 0...peaks {
                    let x = x0 + size.width * CGFloat(p) / CGFloat(peaks)
                    let up = (p % 2 == 0) ? 0.0 : layer.2 * CGFloat(0.6 + 0.4 * sin(Double(p * 3 + i)))
                    path.addLine(to: CGPoint(x: x, y: size.height * layer.1 - up))
                }
                path.addLine(to: CGPoint(x: x0 + size.width, y: size.height))
                path.closeSubpath()
                ctx.addPath(path)
                ctx.fillPath()
            }
        }
        // جسم مضيء يتحرك (للتأكد من سلاسة الحركة)
        let px = size.width * CGFloat(0.5 + 0.38 * sin(t * 1.3))
        let py = size.height * CGFloat(0.35 + 0.08 * cos(t * 2.1))
        ctx.setFillColor(UIColor(red: 0.24, green: 0.88, blue: 1, alpha: 0.9).cgColor)
        ctx.fillEllipse(in: CGRect(x: px - 28, y: py - 28, width: 56, height: 56))
    }

    private static func drawSubtitle(_ text: String, size: CGSize) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 46, weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: para
        ]
        let maxW = size.width * 0.8
        let bounds = (text as NSString).boundingRect(with: CGSize(width: maxW, height: 300),
                                                     options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
        let box = CGRect(x: (size.width - bounds.width) / 2 - 30, y: size.height - bounds.height - 110,
                         width: bounds.width + 60, height: bounds.height + 34)
        UIColor(white: 0, alpha: 0.6).setFill()
        UIBezierPath(roundedRect: box, cornerRadius: 18).fill()
        (text as NSString).draw(with: box.insetBy(dx: 30, dy: 17), options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
    }
}

// MARK: - فيديو من مكتبة الصور (مثلًا تسجيل لعبك من البلايستيشن)

final class VideoFileSource: NSObject, StreamSource {
    let name = "فيديو من الصور"
    var onFrame: ((CVPixelBuffer) -> Void)?

    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private var link: CADisplayLink?
    private var loopObserver: NSObjectProtocol?

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        item.add(output)
        player = AVPlayer(playerItem: item)
        super.init()
        loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            self?.player.seek(to: .zero)
            self?.player.play()
        }
    }

    func start() {
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        player.play()
    }

    func stop() {
        link?.invalidate()
        link = nil
        player.pause()
        if let o = loopObserver { NotificationCenter.default.removeObserver(o) }
        loopObserver = nil
    }

    func setDucked(_ ducked: Bool) {
        player.volume = ducked ? 0.2 : 1.0
    }

    @objc private func tick() {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let pb = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        onFrame?(pb)
    }
}

/// لاستيراد فيديو من PhotosPicker.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedMovie(url: dst)
        }
    }
}

// MARK: - شبكة معايرة النظارة

enum CalibrationPattern {
    static func make(width: Int, height: Int) -> CVPixelBuffer? {
        guard let pool = PixelBufferPool.make(width: width, height: height) else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let pb = out else { return nil }
        PixelBufferPool.draw(into: pb) { ctx, size in
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(2)
            let step: CGFloat = 80
            var x: CGFloat = size.width.truncatingRemainder(dividingBy: step) / 2
            while x < size.width { ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            var y: CGFloat = size.height.truncatingRemainder(dividingBy: step) / 2
            while y < size.height { ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            ctx.strokePath()
            // دوائر عند الزوايا ونص كل طرف حيث يظهر الانحراف أوضح، ودائرة بالنص للمقارنة (لازم تكون نظيفة)
            ctx.setLineWidth(4)
            for (cx, cy) in [(0.08, 0.1), (0.92, 0.1), (0.08, 0.9), (0.92, 0.9), (0.5, 0.5),
                             (0.04, 0.5), (0.96, 0.5), (0.5, 0.07), (0.5, 0.93)] {
                ctx.strokeEllipse(in: CGRect(x: size.width * cx - 40, y: size.height * cy - 40, width: 80, height: 80))
            }
        }
        return pb
    }
}
