import Foundation
import VideoToolbox
import CoreMedia

/// يفك ترميز فيديو البلايستيشن (H.264 أو H.265) بمعالج الفيديو في الآيفون،
/// ويُخرج فريمات BGRA جاهزة لخط معالجة Metal.
final class VideoDecoder {
    var onFrame: ((CVPixelBuffer) -> Void)?
    private let hevc: Bool
    private var vps: Data?, sps: Data?, pps: Data?
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    init(hevc: Bool) { self.hevc = hevc }

    deinit { invalidate() }

    func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
    }

    /// يستقبل وحدة كاملة بصيغة Annex‑B. يرجع false إذا تعذر فكها (فيطلب الجهاز فريمًا مفتاحيًا).
    func decode(_ ptr: UnsafePointer<UInt8>, count: Int) -> Bool {
        let nals = Self.splitAnnexB(ptr, count: count)
        var frameNALs: [Data] = []
        var paramsChanged = false

        for nal in nals where !nal.isEmpty {
            if hevc {
                let type = (nal[nal.startIndex] >> 1) & 0x3F
                switch type {
                case 32: if vps != nal { vps = nal; paramsChanged = true }
                case 33: if sps != nal { sps = nal; paramsChanged = true }
                case 34: if pps != nal { pps = nal; paramsChanged = true }
                case 0...31: frameNALs.append(nal)
                default: break   // AUD / SEI
                }
            } else {
                let type = nal[nal.startIndex] & 0x1F
                switch type {
                case 7: if sps != nal { sps = nal; paramsChanged = true }
                case 8: if pps != nal { pps = nal; paramsChanged = true }
                case 1, 5: frameNALs.append(nal)
                default: break
                }
            }
        }

        if paramsChanged || session == nil {
            guard rebuild() else { return frameNALs.isEmpty }
        }
        guard let session, let format, !frameNALs.isEmpty else { return true }

        // AVCC: كل NAL مسبوق بطوله (4 بايت)
        var payload = Data(capacity: frameNALs.reduce(0) { $0 + $1.count + 4 })
        for nal in frameNALs {
            var len = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &len) { payload.append(contentsOf: $0) }
            payload.append(nal)
        }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                 blockLength: payload.count, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: payload.count,
                                                 flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return false }
        let copied = payload.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count)
        }
        guard copied == kCMBlockBufferNoErr else { return false }

        var sample: CMSampleBuffer?
        var size = payload.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return false }

        var ok = true
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            if status == noErr, let image { self?.onFrame?(image) } else { ok = false }
        }
        if status == kVTInvalidSessionErr { invalidate() }
        return status == noErr && ok
    }

    private func rebuild() -> Bool {
        invalidate()
        let sets: [Data]
        if hevc {
            guard let vps, let sps, let pps else { return false }
            sets = [vps, sps, pps]
        } else {
            guard let sps, let pps else { return false }
            sets = [sps, pps]
        }
        guard let fd = Self.makeFormat(sets, hevc: hevc) else { return false }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]
        var s: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fd,
                                                  decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
                                                  outputCallback: nil, decompressionSessionOut: &s)
        guard status == noErr, let s else { return false }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = fd
        session = s
        return true
    }

    private static func makeFormat(_ sets: [Data], hevc: Bool) -> CMVideoFormatDescription? {
        let buffers = sets.map { d -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: d.count)
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map { $0.count }
        var fd: CMFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { pp in
            sizes.withUnsafeBufferPointer { ss in
                if hevc {
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: pp.baseAddress!, parameterSetSizes: ss.baseAddress!,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fd)
                } else {
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: pp.baseAddress!, parameterSetSizes: ss.baseAddress!,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
                }
            }
        }
        return status == noErr ? fd : nil
    }

    /// يقسم بيانات Annex‑B إلى وحدات NAL بدون رموز البداية.
    static func splitAnnexB(_ p: UnsafePointer<UInt8>, count n: Int) -> [Data] {
        var result: [Data] = []
        var i = 0
        var start = -1
        while i + 2 < n {
            if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    if end > start && p[end - 1] == 0 { end -= 1 }   // رمز من 4 بايت
                    result.append(Data(bytes: p + start, count: end - start))
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0 && start < n {
            result.append(Data(bytes: p + start, count: n - start))
        }
        return result
    }
}
