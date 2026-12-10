import SwiftUI

/// معالج معايرة الانحراف اللوني خطوة بخطوة (طريقة التطابق).
struct CAWizardView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @EnvironmentObject var system: SystemMonitor
    @Environment(\.dismiss) private var dismiss

    @State private var full = true
    @State private var started = false
    @State private var index = 0
    @State private var offsets: [Double] = []
    @State private var result: CACalibration.Params?
    @State private var fitting = false
    @State private var applied = false

    private var steps: [CACalibration.Step] { CACalibration.steps(full: full) }

    private var eye: CGSize {
        guard let d = system.externalDisplay else { return CGSize(width: 1920, height: 1080) }
        let sbs = settings.value.externalMode == 0 && Double(d.width) / Double(max(d.height, 1)) > 3
        return CGSize(width: sbs ? d.width / 2 : d.width, height: d.height)
    }

    private var current: CACalibration.Params {
        let s = settings.value
        return .init(red: s.caRed, blue: s.caBlue, falloff: s.caFalloff, centerX: s.caCenterX, centerY: s.caCenterY)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if system.externalDisplay == nil {
                        PortalSection(footer: "وصّل النظارة بمنفذ USB‑C وارجع لهون.") {
                            PortalRow(icon: "eyeglasses", title: "النظارة مش موصولة", iconColor: Theme.amber) { EmptyView() }
                        }
                    } else if let r = result {
                        resultView(r)
                    } else if fitting {
                        ProgressView("عم احسب القيم…").frame(maxWidth: .infinity, minHeight: 200)
                    } else if started {
                        stepView
                    } else {
                        intro
                    }
                }
                .padding(16)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("معايرة دقيقة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
        }
        .onDisappear {
            engine.caProbe = nil
            engine.calibrationMode = false
        }
    }

    // MARK: البداية

    private var intro: some View {
        VStack(alignment: .leading, spacing: 22) {
            PortalSection(header: "كيف بتشتغل", footer: "بكل خطوة بتشوف بالنظارة خطوط خضرا وفوقها خطوط حمرا (أو زرقا). حرّك الملوّنة بالأسهم لحتى تركب على الخضرا بالضبط: الخط بيصير أصفر صافي (أو سماوي) بدون حافة حمرا أو خضرا. بالنص في نفس الخطوط متطابقة لتقارن عليها. بوضع 3D سكّر عين وحدة.") {
                PortalRow(icon: "scope", title: "خطوط بنقاط مختلفة من العدسة", subtitle: "الأطراف، فوق وتحت، ونص المسافة") { EmptyView() }
                PortalRow(icon: "function", title: "التطبيق بيحسب القيم لحاله", subtitle: "الأحمر، الأزرق، التدرج، ومركز العدسة") { EmptyView() }
            }
            PortalSection(header: "نوع المعايرة") {
                Button { full = true } label: {
                    PortalRow(icon: full ? "checkmark.circle.fill" : "circle", title: "دقيقة · 10 خطوات",
                              subtitle: "بتحسب كل شي، حتى مركز العدسة والتدرج") { EmptyView() }
                }.buttonStyle(.plain)
                Button { full = false } label: {
                    PortalRow(icon: full ? "circle" : "checkmark.circle.fill", title: "سريعة · 4 خطوات",
                              subtitle: "الأطراف بس، والتدرج بيضل متل ما هو") { EmptyView() }
                }.buttonStyle(.plain)
            }
            Button {
                offsets = steps.map { CACalibration.predicted($0, params: current, eye: eye) }
                    .map { ($0 * 4).rounded() / 4 }
                index = 0
                started = true
                engine.calibrationMode = true
                showProbe()
            } label: {
                Text("ابدأ المعايرة").font(.headline).foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.brandGradient, in: Capsule())
            }
        }
    }

    // MARK: الخطوة

    private var stepView: some View {
        let step = steps[index]
        let colorName = step.channel == 0 ? "الأحمر" : "الأزرق"
        let tint = step.channel == 0 ? Theme.rose : Color(hex: 0x5E9BFF)
        return VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("الخطوة \(index + 1) من \(steps.count)").font(.subheadline).foregroundStyle(Theme.sub)
                Text("\(step.zone.name) · \(colorName)").font(.title2.bold())
                ProgressView(value: Double(index + 1), total: Double(steps.count)).tint(Theme.cyan)
            }

            HStack(alignment: .top, spacing: 16) {
                ZoneMap(zone: step.zone, tint: tint).frame(width: 130, height: 74)
                Text("طّلع على الدائرة بالنظارة. حرّك \(colorName) باتجاه الأخضر لحتى يختفي اللون من الحواف ويصير الخط \(step.channel == 0 ? "أصفر" : "سماوي") صافي متل الخطوط بالنص.")
                    .font(.footnote).foregroundStyle(Theme.sub)
            }

            VStack(spacing: 14) {
                Text(String(format: "%+.2f بكسل", offsets[index]))
                    .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    .environment(\.layoutDirection, .leftToRight)
                HStack(spacing: 10) {
                    nudge(step.axis == 0 ? "chevron.left.2" : "chevron.up.2", -1)
                    nudge(step.axis == 0 ? "chevron.left" : "chevron.up", -0.25)
                    nudge(step.axis == 0 ? "chevron.right" : "chevron.down", 0.25)
                    nudge(step.axis == 0 ? "chevron.right.2" : "chevron.down.2", 1)
                }
                .environment(\.layoutDirection, .leftToRight)
                Text("الأسهم المزدوجة بكسل كامل، والمفردة ربع بكسل.").font(.caption).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))

            HStack(spacing: 10) {
                Button {
                    if index > 0 { index -= 1; showProbe() } else { started = false; engine.caProbe = nil }
                } label: {
                    Text("رجوع").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        .background(Theme.cardHi, in: Capsule())
                }
                Button {
                    if index < steps.count - 1 { index += 1; showProbe() } else { finish() }
                } label: {
                    Text(index < steps.count - 1 ? "التالي" : "احسب").font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Theme.brandGradient, in: Capsule())
                }
            }
            .foregroundStyle(Theme.text)
        }
    }

    private func nudge(_ icon: String, _ delta: Double) -> some View {
        Button {
            offsets[index] = min(max(offsets[index] + delta, -40), 40)
            showProbe()
        } label: {
            Image(systemName: icon).font(.title3.weight(.semibold))
                .frame(width: 62, height: 54)
                .glassEffect(.regular.interactive(), in: Capsule())
        }
        .foregroundStyle(Theme.text)
        .buttonRepeatBehavior(.enabled)
    }

    private func showProbe() {
        let st = steps[index]
        engine.caProbe = CAProbe(x: st.zone.x, y: st.zone.y, axis: st.zone.axis, channel: st.channel, offset: offsets[index])
    }

    private func finish() {
        engine.caProbe = nil
        fitting = true
        let ms = zip(steps, offsets).map { CACalibration.Measurement(step: $0, offset: $1) }
        let eye = self.eye, cur = self.current
        Task.detached(priority: .userInitiated) {
            let r = CACalibration.fit(ms, eye: eye, current: cur)
            await MainActor.run { result = r; fitting = false }
        }
    }

    // MARK: النتيجة

    private func resultView(_ r: CACalibration.Params) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            PortalSection(header: "النتيجة", footer: String(format: "الخطأ المتبقي بالمتوسط %.2f بكسل. أقل من 0.5 ممتاز؛ إذا أكبر من 1 عيد المعايرة بتركيز أكتر.", r.rms)) {
                row("الأحمر عند الحواف", String(format: "%+.2f%%", r.red), String(format: "%+.2f%%", current.red))
                row("الأزرق عند الحواف", String(format: "%+.2f%%", r.blue), String(format: "%+.2f%%", current.blue))
                row("التدرج نحو الحواف", String(format: "×%.2f", r.falloff), String(format: "×%.2f", current.falloff))
                row("مركز العدسة يمين/يسار", String(format: "%+.1f%%", r.centerX), String(format: "%+.1f%%", current.centerX))
                row("مركز العدسة فوق/تحت", String(format: "%+.1f%%", r.centerY), String(format: "%+.1f%%", current.centerY))
            }
            Button {
                settings.value.caEnabled = true
                settings.value.caRed = (r.red * 50).rounded() / 50
                settings.value.caBlue = (r.blue * 50).rounded() / 50
                settings.value.caFalloff = (r.falloff * 10).rounded() / 10
                settings.value.caCenterX = (r.centerX * 2).rounded() / 2
                settings.value.caCenterY = (r.centerY * 2).rounded() / 2
                applied = true
                engine.calibrationMode = true   // شبكة المعايرة للتأكد
            } label: {
                Text(applied ? "انحفظت ✓ — شوف الشبكة بالنظارة" : "طبّق واحفظ").font(.headline).foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.brandGradient, in: Capsule())
            }
            Button("عيد المعايرة") {
                result = nil; applied = false; started = false
                engine.calibrationMode = false
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func row(_ title: String, _ new: String, _ old: String) -> some View {
        PortalRow(icon: "slider.horizontal.below.rectangle", title: title, subtitle: "كان " + old) {
            Text(new).font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.cyan)
                .environment(\.layoutDirection, .leftToRight)
        }
    }
}

private extension CACalibration.Step {
    var axis: Int { zone.axis }
}

/// رسم صغير لشاشة النظارة ومكان الخطوة عليها.
private struct ZoneMap: View {
    var zone: CACalibration.Zone
    var tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Theme.cardHi)
                Circle().fill(Theme.muted.opacity(0.5)).frame(width: 6, height: 6)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                Circle().stroke(tint, lineWidth: 2).frame(width: 18, height: 18)
                    .position(x: zone.x * geo.size.width, y: zone.y * geo.size.height)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
