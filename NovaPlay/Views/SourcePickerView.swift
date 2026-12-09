import SwiftUI
import PhotosUI

struct SourcePickerView: View {
    var onPick: (StreamSource) -> Void
    @ObservedObject private var paired = PairedConsoles.shared
    @State private var videoItem: PhotosPickerItem?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if paired.list.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("لا يوجد جهاز مربوط بعد").font(.subheadline.weight(.semibold))
                            Text("اربط البلايستيشن مرة واحدة من تبويب «الأجهزة»، وبعدها تلعب منه مباشرة من هنا.")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(paired.list) { c in
                            Button { onPick(PS5StreamSource(console: c)) } label: {
                                row("العب على \(c.nickname.isEmpty ? "PlayStation 5" : c.nickname)",
                                    c.psnOnly ? "عبر حساب PlayStation · من أي مكان" :
                                    (c.canUsePSN || c.remoteHost != nil ? "في البيت أو من خارجه · يوقظ الجهاز تلقائيًا" : "بث مباشر عبر الشبكة المحلية · يوقظ الجهاز تلقائيًا"),
                                    c.psnOnly ? "network" : "gamecontroller.fill", Theme.cyan)
                            }
                        }
                    }
                } header: {
                    Text("البلايستيشن")
                }

                Section {
                    Button { onPick(DemoSource()) } label: {
                        row("مشهد تجريبي", "اختبر الترقية وتوليد الفريمات والترجمة والدبلجة", "sparkles", Theme.lilac)
                    }
                    PhotosPicker(selection: $videoItem, matching: .videos) {
                        row("فيديو لعبة من الصور", "شغّل تسجيلًا للعبة مع الترجمة والدبلجة", "film.stack", Theme.amber)
                    }
                    if loading { ProgressView("جارٍ تحميل الفيديو…") }
                } header: {
                    Text("تجربة")
                }
            }
            .navigationTitle("اختر المصدر")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: videoItem) {
                guard let item = videoItem else { return }
                loading = true
                Task {
                    let movie = try? await item.loadTransferable(type: PickedMovie.self)
                    await MainActor.run {
                        loading = false
                        if let movie { onPick(VideoFileSource(url: movie.url)) }
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ sub: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 40, height: 40)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Text(sub).font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 4)
    }
}
