import SwiftUI

/// لوحة جانبية داخل شاشة اللعب: إعدادات التطبيق واللقطات والأجهزة بدون ما ينقطع البث.
/// الصورة بتضل شغّالة على يسارها، فبتشوف تأثير تغيير الإعدادات (الألوان، الترجمة…) مباشرة.
struct AppDrawer: View {
    var onClose: () -> Void
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("القسم", selection: $tab) {
                    Text("الإعدادات").tag(0)
                    Text("اللقطات").tag(1)
                    Text("الأجهزة").tag(2)
                }
                .pickerStyle(.segmented)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Theme.sub)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("إغلاق اللوحة")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Group {
                switch tab {
                case 1:
                    NavigationStack { ClipsView() }
                case 2:
                    NavigationStack { DevicesView() }
                default:
                    NavigationStack { SettingsView() }
                }
            }
        }
        .containerRelativeFrame(.horizontal) { width, _ in min(460, width * 0.58) }
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.5), radius: 20)
    }
}
