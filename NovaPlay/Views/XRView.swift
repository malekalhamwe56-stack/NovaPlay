import SwiftUI

/// وضع نظارات XR: الأجهزة المتصلة + تصحيح الانحراف اللوني الجانبي + حجم الشاشة.
struct XRView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @EnvironmentObject var system: SystemMonitor
    @State private var showWizard = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                DevicesList()

                VStack(alignment: .leading, spacing: 10) {
                    Text("تصحيح الانحراف اللوني الجانبي").font(.headline)
                    Text("عدسة النظارة بتصغّر الأحمر (بيرجع لجوّا) وبتكبّر الأزرق (بيطلع لبرّا)، والفرق صفر بالنص وبيكبر بسرعة نحو الحواف. التطبيق بيبعت كل لون معكوس هالتشوّه، فبتوصل الصورة نظيفة لعينك.")
                        .font(.footnote).foregroundStyle(Theme.sub)

                    CAPreview(red: settings.value.caRed, blue: settings.value.caBlue)
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .overlay(alignment: .topLeading) {
                            Text("هذا ما يُرسل للنظارة (مكبّر للتوضيح)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(.black.opacity(0.7), in: Capsule())
                                .padding(10)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.borderHi))

                    VStack(spacing: 14) {
                        Toggle("تفعيل التصحيح", isOn: $settings.value.caEnabled).tint(Theme.cyan)

                        Button { showWizard = true } label: {
                            Label("معايرة دقيقة خطوة بخطوة", systemImage: "scope")
                                .font(.subheadline.bold())
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Theme.brandGradient, in: Capsule())
                        }

                        Button {
                            settings.value.caEnabled = true
                            settings.value.caRed = Self.beastPreset.red
                            settings.value.caBlue = Self.beastPreset.blue
                            settings.value.caFalloff = Self.beastPreset.falloff
                            settings.value.caCenterX = 0
                            settings.value.caCenterY = 0
                        } label: {
                            Label("ابدأ من قيم Beast XR (من تحليل الصور)", systemImage: "wand.and.stars")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(Theme.cyan)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.cyan.opacity(0.6)))
                        }

                        slider("الأحمر عند الحواف (+ يكبّره)", value: $settings.value.caRed, range: -2...2, step: 0.02, color: Theme.rose, format: "%+.2f%%")
                        slider("الأزرق عند الحواف (− يصغّره)", value: $settings.value.caBlue, range: -2...2, step: 0.02, color: Color(hex: 0x7AA8FF), format: "%+.2f%%")
                        slider("كيف يكبر نحو الحواف", value: $settings.value.caFalloff, range: 0.5...3, step: 0.1, color: Theme.text, format: "×%.1f")
                        slider("مركز العدسة: يمين/يسار", value: $settings.value.caCenterX, range: -15...15, step: 0.5, color: Theme.lilac, format: "%+.1f%%")
                        slider("مركز العدسة: فوق/تحت", value: $settings.value.caCenterY, range: -15...15, step: 0.5, color: Theme.lilac, format: "%+.1f%%")
                        slider("حدة الصورة", value: $settings.value.sharpen, range: 0...1, step: 0.05, color: Theme.mint, format: "%.2f")

                        HStack(spacing: 8) {
                            Button {
                                engine.calibrationMode.toggle()
                            } label: {
                                Text(engine.calibrationMode ? "إيقاف شبكة المعايرة" : "اعرض شبكة المعايرة على النظارة")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.bg)
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .disabled(system.externalDisplay == nil)
                            .opacity(system.externalDisplay == nil ? 0.5 : 1)

                            Button("تصفير") {
                                settings.value.caRed = 0
                                settings.value.caBlue = 0
                                settings.value.caFalloff = 1.5
                                settings.value.caCenterX = 0
                                settings.value.caCenterY = 0
                            }
                            .font(.subheadline)
                            .frame(minWidth: 70, minHeight: 46)
                            .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.borderHi))
                        }

                        if system.externalDisplay == nil {
                            Text("وصّل النظارة بمنفذ USB‑C لتفعيل المعايرة.")
                                .font(.caption).foregroundStyle(Theme.muted)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("البس النظارة وشغّل الشبكة، وطّلع على الدوائر عند الأطراف:")
                                Text("• أزرق على الحافة **الخارجية** للخطوط ← حرّك الأزرق لليسار. على الداخلية ← لليمين.")
                                Text("• أحمر على الحافة **الداخلية** (جهة النص) ← حرّك الأحمر لليمين. على الخارجية ← لليسار.")
                                Text("• طرف ألوانه أقوى من التاني ← حرّك «مركز العدسة» نحو الطرف الأنظف.")
                                Text("• لما تصير الخطوط بيضاء من النص للحواف، خلصت. القيم بتنحفظ لحالها.")
                            }
                            .font(.caption).foregroundStyle(Theme.muted)
                        }

                        Text(is3D
                             ? "وضع 3D شغّال: كل عين إلها تصحيح لحالها، ومركز العدسة بينعكس للعين اليمين. سكّر عين وحدة بالمعايرة لتشوف كل عين لحالها."
                             : "إذا النظارة فيها وضع 3D (جنبًا إلى جنب) وشغّلته من أزرارها، التطبيق بيبعت الصورة لكل عين لحالها وبيصحح كل عين لحالها تلقائيًا.")
                            .font(.caption).foregroundStyle(is3D ? Theme.mint : Theme.muted)
                    }
                    .padding(14)
                    .novaCard(radius: 18)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("حجم الشاشة الافتراضية").font(.headline)
                    Picker("الحجم", selection: $settings.value.screenInches) {
                        ForEach([80, 120, 150, 200], id: \.self) { Text("\($0)″").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("الترجمة العربية داخل النظارة", isOn: $settings.value.subtitlesOnGlasses)
                        .tint(Theme.cyan)
                        .padding(.top, 4)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("ملاحظة").font(.subheadline.bold())
                    Text("تثبيت الشاشة في المكان (3DoF) وتعتيم العدسات يتحكم فيهما من أزرار النظارة نفسها. التطبيق يرسل الصورة بدقة شاشة النظارة الكاملة وبأعلى معدل تحديث تدعمه.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .novaCard(radius: 18)
            }
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("وضع نظارات XR")
        .onDisappear { engine.calibrationMode = false }
        .sheet(isPresented: $showWizard) {
            CAWizardView()
                .environment(\.layoutDirection, .rightToLeft)
        }
    }

    /// نقطة بداية من تحليل صور Beast XR: العدسة بتصغّر الأحمر ~0.35% وبتكبّر الأزرق ~0.25% عند الحافة الأفقية،
    /// والإزاحة صفر بالنص وبتكبر مثل r^2.5 تقريبًا. القياس من ثلاث صور خفّف الحواف الملوّنة 50–80%.
    static let beastPreset = (red: 0.35, blue: -0.25, falloff: 1.5)

    /// النظارة بوضع 3D: الشاشة الخارجية 32:9 (عينين جنبًا إلى جنب).
    private var is3D: Bool {
        guard let d = system.externalDisplay, d.height > 0 else { return false }
        return Double(d.width) / Double(d.height) > 3.0
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, color: Color, format: String) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(color)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.footnote).monospacedDigit().foregroundStyle(Theme.sub)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Slider(value: value, in: range, step: step).tint(color)
        }
    }
}

/// معاينة: ثلاث طبقات (أحمر، أخضر، أزرق) تُجمع بالضوء — عند التطابق تظهر بيضاء.
struct CAPreview: View {
    var red: Double
    var blue: Double

    var body: some View {
        ZStack {
            Color.black
            grid(.red).scaleEffect(1 + red / 100 * 8)
            grid(.green)
            grid(.blue).scaleEffect(1 + blue / 100 * 8)
            RadialGradient(colors: [.clear, .black.opacity(0.5)], center: .center, startRadius: 80, endRadius: 260)
        }
        .compositingGroup()
    }

    private func grid(_ color: Color) -> some View {
        Canvas { ctx, size in
            var p = Path()
            let step: CGFloat = 28
            var x = (size.width.truncatingRemainder(dividingBy: step)) / 2
            while x <= size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            var y = (size.height.truncatingRemainder(dividingBy: step)) / 2
            while y <= size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            ctx.stroke(p, with: .color(color), lineWidth: 2)
        }
        .blendMode(.plusLighter)
    }
}
