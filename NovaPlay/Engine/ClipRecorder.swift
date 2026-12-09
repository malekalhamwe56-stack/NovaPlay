import Foundation
import ReplayKit
import Photos

/// مسجّل اللحظات: يحتفظ دائمًا بآخر ثواني من اللعب، وتحفظها بلمسة في الصور.
/// (حد آبل لمقاطع ReplayKit هو 15 ثانية لكل مقطع.)
final class ClipRecorder: ObservableObject {
    static let shared = ClipRecorder()
    static let clipSeconds: TimeInterval = 15

    @Published private(set) var isBuffering = false
    @Published private(set) var message: String?

    func setEnabled(_ on: Bool) {
        let rec = RPScreenRecorder.shared()
        if on {
            rec.startClipBuffering { [weak self] error in
                DispatchQueue.main.async {
                    self?.isBuffering = error == nil
                    if let error { self?.message = "تعذر التشغيل: \(error.localizedDescription)" }
                }
            }
        } else {
            rec.stopClipBuffering { [weak self] _ in
                DispatchQueue.main.async { self?.isBuffering = false }
            }
        }
    }

    func saveLastClip() {
        guard isBuffering else { message = "فعّل مسجّل اللحظات أولًا"; return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NOVA-\(UUID().uuidString).mp4")
        RPScreenRecorder.shared().exportClip(to: url, duration: Self.clipSeconds) { [weak self] error in
            if let error {
                DispatchQueue.main.async { self?.message = "فشل الحفظ: \(error.localizedDescription)" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { ok, _ in
                DispatchQueue.main.async { self?.message = ok ? "تم حفظ اللقطة في الصور" : "لم يُسمح بالحفظ في الصور" }
            }
        }
    }

    func clearMessage() { message = nil }
}
