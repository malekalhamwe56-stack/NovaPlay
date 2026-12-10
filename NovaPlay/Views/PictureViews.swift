import SwiftUI

/// ألوان الصورة: أوضاع جاهزة من معايير المعايرة + تحكم يدوي (السطوع، التباين، التشبع، الأسود، الغاما، حرارة اللون).
struct PictureSettingsView: View {
    @EnvironmentObject var settings: AppSettings

    private var currentTitle: String {
        PictureGrade.preset(settings.value.picturePreset)?.title ?? "مخصص"
    }

    /// أي تعديل يدوي بيحوّل الوضع لـ «مخصص».
    private func custom(_ key: WritableKeyPath<NovaSettings, Double>) -> Binding<Double> {
        Binding(get: { settings.value[keyPath: key] },
                set: { v in
                    settings.value[keyPath: key] = v
                    settings.value.picturePreset = "custom"
                })
    }

    var body: some View {
        Form {
            Section {
                ForEach(PictureGrade.presets) { p in
                    Button {
                        PictureGrade.choose(p, in: &settings.value)
                    } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(p.title).font(.body.weight(.semibold))
                                    Text(p.source).font(.caption2).foregroundStyle(.secondary)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                }
                                Text(p.detail).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if settings.value.picturePreset == p.id {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("أوضاع جاهزة")
            } footer: {
                Text("مأخوذة من معايير معايرة الشاشات: Filmmaker Mode من UHD Alliance، وأوضاع ISF للنهار والليل، وغاما ITU-R BT.1886، وتوصيات RTINGS (غاما 2.2 للغرفة المضيئة و2.4 للمظلمة). كلها بأبيض D65 متل ما بتنصنع الألعاب والأفلام. «حيوي» مش معيار، هو للي بيحب الألوان القوية.")
            }

            Section {
                LabeledContent("الوضع الحالي", value: currentTitle)
                slider("السطوع", custom(\.picBrightness), -1...1, 0.05) { v in
                    v == 0 ? "0" : String(format: "%+.2f EV", v)
                }
                slider("التباين", custom(\.picContrast), 0.7...1.4, 0.01) { v in
                    "\(Int((v * 100).rounded()))٪"
                }
                slider("تشبع الألوان", custom(\.picSaturation), 0...2, 0.05) { v in
                    "\(Int((v * 100).rounded()))٪"
                }
                slider("مستوى الأسود", custom(\.picBlack), -0.1...0.1, 0.005) { v in
                    abs(v) < 0.001 ? "0" : String(format: "%+.0f", v * 100)
                }
                slider("الغاما", custom(\.picGamma), 1.8...2.6, 0.05) { v in
                    String(format: "%.2f", v)
                }
                slider("حرارة اللون", custom(\.picTemperature), 5000...8000, 100) { v in
                    "\(Int(v))K" + (abs(v - 6500) < 50 ? " (D65)" : (v < 6500 ? " دافئ" : " بارد"))
                }
                Button("رجّع للأصلي") {
                    if let p = PictureGrade.preset("native") { PictureGrade.choose(p, in: &settings.value) }
                }
            } header: {
                Text("تحكم يدوي")
            } footer: {
                Text("السطوع بدرجات تعريض (EV): ‎+1 = ضعف الإضاءة. الغاما: 2.2 للنهار، 2.4 لليل والنظارة (أسود أعمق). حرارة اللون 6500K هي الأبيض المعياري D65؛ أقل = أصفر دافئ، أكتر = أزرق بارد. مستوى الأسود: + بيبيّن تفاصيل الظل، − بيعمّق الأسود. التغيير بيبين فورًا أثناء اللعب.")
            }
        }
        .navigationTitle("ألوان الصورة")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double,
                        format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
