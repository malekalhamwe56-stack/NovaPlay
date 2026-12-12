import SwiftUI
import UIKit
import Translation

/// شاشة اللعب (أفقي): الصورة بعد المعالجة + المؤشرات + الترجمة + لوحة تحكم سريعة.
struct StreamView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @EnvironmentObject var system: SystemMonitor
    @EnvironmentObject var clips: ClipRecorder
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var link = PS5Link.shared
    @State private var panelOpen = true
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var pinText = ""
    @State private var keyboardDraft = ""
    @State private var logCopied = false
    @State private var showLayoutEditor = false
    @State private var showNames = false
    @State private var appDrawer = false
    @ObservedObject private var profiles = GameProfiles.shared
    @ObservedObject private var names = NameGlossary.shared

    private var ps5Source: PS5StreamSource? { engine.source as? PS5StreamSource }

    private var showPinAlert: Binding<Bool> {
        Binding(get: { if case .pinRequired = link.state { return true }; return false },
                set: { _ in })
    }

    private var glassesConnected: Bool { system.externalDisplay != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if glassesConnected {
                glassesNotice
            } else {
                MetalView().ignoresSafeArea()
                if settings.value.crosshair { CrosshairView() }
            }

            PhoneSubtitles().ignoresSafeArea()

            VStack {
                topBar
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if panelOpen && !appDrawer {
                quickPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 62)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if appDrawer {
                AppDrawer { withAnimation(.snappy) { appDrawer = false } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.top, 62)
                    .padding(.bottom, 10)
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if ps5Source != nil, link.state != .streaming, !link.state.text.isEmpty {
                connectionOverlay
            }

            if let msg = profiles.lastApplied {
                Text(msg)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 70)
                    .task(id: msg) {
                        try? await Task.sleep(for: .seconds(3))
                        profiles.lastApplied = nil
                    }
            }

            if let msg = names.lastLearned, settings.value.translate || settings.value.dub {
                Text(msg)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 64)
                    .onTapGesture { showNames = true }
                    .task(id: msg) {
                        try? await Task.sleep(for: .seconds(4))
                        names.lastLearned = nil
                    }
            }

            if let msg = clips.message {
                Text(msg)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .task {
                        try? await Task.sleep(for: .seconds(2.5))
                        clips.clearMessage()
                    }
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            Orientation.set(.landscape)
            UIApplication.shared.isIdleTimerDisabled = true
            updateTranslation()
        }
        .onDisappear {
            Orientation.set(.portrait)
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: settings.value.translate) { updateTranslation() }
        .onChange(of: settings.value.dub) { updateTranslation() }
        .fullScreenCover(isPresented: $showLayoutEditor) {
            TranslationLayoutEditor()
                .environment(\.layoutDirection, .rightToLeft)
        }
        .sheet(isPresented: $showNames) {
            NavigationStack {
                NamesView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("تم") { showNames = false } } }
            }
            .presentationDetents([.large])
        }
        .translationTask(translationConfig) { session in
            await engine.runTranslation(session)
        }
        .alert(link.state.text, isPresented: showPinAlert) {
            SecureField("رمز الدخول", text: $pinText).keyboardType(.numberPad)
            Button("إرسال") { ps5Source?.submitPin(pinText); pinText = "" }
            Button("إلغاء", role: .cancel) { dismiss() }
        } message: {
            Text("اكتب رمز الدخول الخاص بحسابك على الجهاز.")
        }
        .sheet(isPresented: Binding(get: { link.keyboardText != nil },
                                    set: { if !$0, link.keyboardText != nil { ps5Source?.keyboardDone(accept: false) } })) {
            ConsoleKeyboardSheet(text: $keyboardDraft) { accept in
                ps5Source?.keyboardDone(accept: accept)
            } onChange: { ps5Source?.keyboardChanged($0) }
            .onAppear { keyboardDraft = link.keyboardText ?? "" }
            .presentationDetents([.height(180)])
        }
    }

    private var connectionOverlay: some View {
        VStack(spacing: 14) {
            if link.state.isBusy {
                ProgressView().controlSize(.large).tint(Theme.cyan)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 34)).foregroundStyle(Theme.amber)
            }
            Text(link.consoleName).font(.headline)
            Text(link.state.text)
                .font(.subheadline)
                .foregroundStyle(Theme.sub)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            if !link.state.isBusy {
                HStack(spacing: 12) {
                    Button(logCopied ? "تم النسخ ✓" : "نسخ سجل الاتصال") {
                        UIPasteboard.general.string = ConnectionLog.text + "\n" + link.state.text
                        logCopied = true
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.cyan)
                    .frame(width: 170, height: 44)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.cyan.opacity(0.6)))
                    Button("إغلاق") { dismiss() }
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.bg)
                        .frame(width: 140, height: 44)
                        .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(28)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func updateTranslation() {
        let needed = settings.value.translate || settings.value.dub
        if needed && translationConfig == nil {
            translationConfig = TranslationSession.Configuration(source: Locale.Language(identifier: "en"),
                                                                 target: Locale.Language(identifier: "ar"))
        } else if !needed {
            translationConfig = nil
        }
    }

    // MARK: - الأجزاء

    /// المصدر ← الدقة يلي انرسمت فيها (الترقية القصوى لحد 4K) ← شاشة الجهاز.
    private var resolutionText: String {
        let st = engine.stats
        let src = "\(Int(st.inputSize.height))p"
        let screen = Int(st.outputSize.height)
        let render = Int(st.renderSize.height)
        if st.aiUpscale {
            let h = Int(st.inputSize.height)
            return "\(h / 2)p → \(h >= 2100 ? "4K" : "\(h)p") AI → شاشة \(screen)p"
        }
        guard st.upscaleActive, render > screen + 40 else { return "\(src) → \(screen)p" }
        let r = render >= 2100 ? "4K" : "\(render)p"
        return "\(src) → \(r) → شاشة \(screen)p"
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            stat("الدقة", resolutionText, Theme.cyan)
            stat(engine.stats.aiFrameGen ? "FPS · AI" : "FPS", "\(Int(engine.stats.displayFPS.rounded()))", Theme.lilac)
            stat("المصدر", "\(Int(engine.stats.sourceFPS.rounded()))", Theme.ice)
            stat("المعالجة", String(format: "%.1fms", engine.stats.gpuMs), Theme.mint)
            stat("الشبكة", system.network, Theme.amber)
            if settings.value.thermalAware && system.isThermallyLimited {
                stat("الحرارة", "تخفيف", Theme.rose)
            }
            Spacer()
            circleButton("sparkles", "لوحة الذكاء الاصطناعي", Theme.cyan) {
                withAnimation(.snappy) { panelOpen.toggle() }
            }
            circleButton("gearshape.fill", "إعدادات التطبيق بدون إيقاف البث", appDrawer ? Theme.cyan : Theme.text) {
                withAnimation(.snappy) { appDrawer.toggle() }
            }
            circleButton("record.circle", "احفظ آخر 15 ثانية", Theme.rose) { clips.saveLastClip() }
            circleButton("xmark", "إنهاء الجلسة", Theme.text) { dismiss() }
        }
    }

    private func stat(_ k: String, _ v: String, _ c: Color) -> some View {
        HStack(spacing: 4) {
            Text(k).foregroundStyle(Theme.sub)
            Text(v).fontWeight(.bold).foregroundStyle(c).monospacedDigit()
        }
        .font(.caption2)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .glassEffect(.regular, in: Capsule())
    }

    private func circleButton(_ icon: String, _ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .accessibilityLabel(label)
    }

    private var quickPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("تحكم سريع").font(.footnote.bold()).padding(.bottom, 4)
            quickToggle("ترقية الدقة", $settings.value.upscale)
            quickToggle("توليد الفريمات", $settings.value.frameGen)
            quickToggle("الترجمة العربية", $settings.value.translate)
            quickToggle("الدبلجة", $settings.value.dub)
            if settings.value.translate || settings.value.dub {
                HStack(spacing: 8) {
                    Button { showLayoutEditor = true } label: {
                        Label("تحكم الترجمة", systemImage: "rectangle.dashed").font(.caption2.bold())
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Button { showNames = true } label: {
                        Label("الأسماء \(names.active.count)", systemImage: "person.text.rectangle").font(.caption2.bold())
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .foregroundStyle(Theme.text)
                .padding(.vertical, 4)
            }
            quickToggle("تصحيح حواف النظارة", $settings.value.caEnabled)
            quickToggle("مؤشر التصويب", $settings.value.crosshair)
            if let ps5 = ps5Source, link.state == .streaming {
                HStack(spacing: 8) {
                    Button { ps5.goHome() } label: {
                        Label("الرئيسية", systemImage: "house.fill").font(.caption2.bold())
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Button { ps5.putToRest(); dismiss() } label: {
                        Label("وضع الراحة", systemImage: "moon.fill").font(.caption2.bold())
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .foregroundStyle(Theme.text)
                .padding(.top, 6)
                HStack(spacing: 8) {
                    Button { ps5.setMic(!link.micOn) } label: {
                        Label(link.micOn ? "المايك يعمل" : "المايك", systemImage: link.micOn ? "mic.fill" : "mic.slash.fill")
                            .font(.caption2.bold())
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(link.micOn ? Theme.mint.opacity(0.25) : Theme.cardHi, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .accessibilityLabel(link.micOn ? "إيقاف المايك" : "تشغيل المايك")
                    if profiles.currentTitleID?.isEmpty == false {
                        Button { profiles.saveCurrent() } label: {
                            Label("احفظ للعبة", systemImage: "square.and.arrow.down").font(.caption2.bold())
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .foregroundStyle(Theme.text)
                if let game = link.gameName {
                    Label(game, systemImage: "gamecontroller.fill").font(.caption2).foregroundStyle(Theme.muted)
                        .lineLimit(1).padding(.top, 4)
                }
            }
            if !engine.translationStatus.isEmpty {
                Text(engine.translationStatus).font(.caption2).foregroundStyle(Theme.amber).padding(.top, 4)
            }
        }
        .padding(14)
        .frame(width: 250)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func quickToggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .font(.caption)
            .tint(Theme.cyan)
            .controlSize(.mini)
            .padding(.vertical, 2)
    }

    private var glassesNotice: some View {
        VStack(spacing: 10) {
            let tv = settings.value.externalMode == 1
            Image(systemName: tv ? "tv" : "eyeglasses").font(.system(size: 44)).foregroundStyle(Theme.cyan)
            Text(tv ? "اللعبة معروضة على التلفزيون" : "اللعبة معروضة على النظارة").font(.title3.bold())
            if let d = system.externalDisplay {
                Text("\(d.width)×\(d.height) · \(d.maxFPS)Hz").font(.callout).foregroundStyle(Theme.sub).monospacedDigit()
            }
        }
    }
}

/// مؤشر تصويب يرسم فوق منتصف الشاشة.
struct CrosshairView: View {
    @EnvironmentObject var settings: AppSettings
    static let colors: [Color] = [Theme.cyan, Theme.mint, Theme.rose, .white]

    var body: some View {
        let s = CGFloat(settings.value.crosshairSize)
        let color = Self.colors[min(max(settings.value.crosshairColor, 0), Self.colors.count - 1)]
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let gap = s * 0.25
            var p = Path()
            p.move(to: CGPoint(x: c.x - s, y: c.y)); p.addLine(to: CGPoint(x: c.x - gap, y: c.y))
            p.move(to: CGPoint(x: c.x + gap, y: c.y)); p.addLine(to: CGPoint(x: c.x + s, y: c.y))
            p.move(to: CGPoint(x: c.x, y: c.y - s)); p.addLine(to: CGPoint(x: c.x, y: c.y - gap))
            p.move(to: CGPoint(x: c.x, y: c.y + gap)); p.addLine(to: CGPoint(x: c.x, y: c.y + s))
            ctx.stroke(p, with: .color(.black.opacity(0.6)), lineWidth: 4)
            ctx.stroke(p, with: .color(color), lineWidth: 2)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)), with: .color(color))
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

/// لوحة مفاتيح الآيفون للكتابة على الجهاز (بحث، رسائل، كلمات مرور) بدل الكتابة حرفًا حرفًا باليد.
private struct ConsoleKeyboardSheet: View {
    @Binding var text: String
    let onDone: (Bool) -> Void
    let onChange: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("الكتابة على البلايستيشن").font(.headline)
            TextField("اكتب هنا…", text: $text)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { onDone(true) }
                .onChange(of: text) { onChange(text) }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 14))
            HStack {
                Button("إلغاء", role: .cancel) { onDone(false) }
                Spacer()
                Button("تم") { onDone(true) }.bold()
            }
        }
        .padding(20)
        .onAppear { focused = true }
    }
}
