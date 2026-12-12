import SwiftUI

// ───────────────────────────────────────────────────────────────
//  الترجمة: فقاعة الترجمة، مكانها على الآيفون والنظارة، محرر المنطقة والمكان، والأسماء.
// ───────────────────────────────────────────────────────────────

enum VideoFit {
    /// مكان صورة اللعبة داخل مساحة معينة (ملاءمة مع الحفاظ على النسبة، ثم تصغير اختياري من المنتصف).
    static func rect(aspect: CGFloat, in size: CGSize, scale: CGFloat = 1) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        var w = size.width, h = w / aspect
        if h > size.height { h = size.height; w = h * aspect }
        w *= scale; h *= scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    static func map(_ n: CGRect, into r: CGRect) -> CGRect {
        CGRect(x: r.minX + n.minX * r.width, y: r.minY + n.minY * r.height,
               width: n.width * r.width, height: n.height * r.height)
    }

    static func aspect(_ stats: RenderStats) -> CGFloat {
        let s = stats.inputSize
        return s.width > 0 && s.height > 0 ? s.width / s.height : 16.0 / 9.0
    }
}

struct SubtitleBubble: View {
    var original: String
    var arabic: AttributedString
    var showOriginal: Bool
    var fontSize: CGFloat
    var bgOpacity: Double
    var dub = false

    init(original: String, arabic: AttributedString, showOriginal: Bool, fontSize: CGFloat, bgOpacity: Double, dub: Bool = false) {
        self.original = original; self.arabic = arabic; self.showOriginal = showOriginal
        self.fontSize = fontSize; self.bgOpacity = bgOpacity; self.dub = dub
    }

    init(original: String, arabic: String, showOriginal: Bool, fontSize: CGFloat, bgOpacity: Double, dub: Bool = false) {
        self.init(original: original, arabic: AttributedString(arabic), showOriginal: showOriginal,
                  fontSize: fontSize, bgOpacity: bgOpacity, dub: dub)
    }

    var body: some View {
        VStack(spacing: 4) {
            if dub {
                Label("دبلجة عربية", systemImage: "waveform")
                    .font(.system(size: max(10, fontSize * 0.5), weight: .semibold))
                    .foregroundStyle(Theme.mint)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Color.black.opacity(0.6), in: Capsule())
            }
            VStack(spacing: 2) {
                if showOriginal && !original.isEmpty {
                    Text(original)
                        .font(.system(size: max(10, fontSize * 0.6)))
                        .foregroundStyle(.white.opacity(0.62))
                        .environment(\.layoutDirection, .leftToRight)
                }
                Text(arabic)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, fontSize * 0.9)
            .padding(.vertical, fontSize * 0.5)
            .background(Color.black.opacity(bgOpacity), in: RoundedRectangle(cornerRadius: fontSize * 0.7, style: .continuous))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// مكان الفقاعة الذي اختاره اللاعب.
private struct SubtitlePlacement {
    var center: CGPoint
    var maxWidth: CGFloat

    static func make(area: CGSize, pos: NormPoint, maxWidth: CGFloat) -> SubtitlePlacement {
        let x = min(max(pos.x, 0.06), 0.94) * area.width
        let y = min(max(pos.y, 0.05), 0.95) * area.height
        return SubtitlePlacement(center: CGPoint(x: x, y: y), maxWidth: maxWidth)
    }
}

// MARK: - الترجمة مكان النص الأصلي

/// فقرة مترجمة مرسومة فوق النص الإنجليزي بالضبط، بنفس لون الخط والخلفية.
struct InPlaceBlockView: View {
    let block: OverlayBlock
    let videoRect: CGRect
    var fontScale: Double = 1
    var colored = true

    var body: some View {
        let r = VideoFit.map(block.box, into: videoRect)
        let lh = max(6, block.lineHeight * videoRect.height)
        let padX = lh * 0.45, padY = lh * 0.3
        let w = max(r.width, lh * 2.5) + padX * 2
        let h = max(r.height, lh * CGFloat(block.lineCount)) + padY * 2
        let st = block.style
        let x: CGFloat = {
            switch block.align {
            case .left: return r.minX - padX + w / 2
            case .right: return r.maxX + padX - w / 2
            case .center: return r.midX
            }
        }()
        ZStack {
            // يغطي الإنجليزي: سادة بلون المربع، أو بقعة ناعمة الأطراف فوق مشهد اللعبة
            RoundedRectangle(cornerRadius: min(lh * 0.35, 10), style: .continuous)
                .fill(st.bg.color.opacity(st.solid ? 1 : 0.9))
                .blur(radius: st.solid ? 0 : lh * 0.22)
            Text(ArabicRun.attributed(block.runs, colored: colored))
                .font(.system(size: max(8, lh * 0.8 * fontScale), weight: .semibold))
                .foregroundStyle(st.text.color)
                .multilineTextAlignment(textAlignment)
                .lineLimit(max(2, block.lineCount + 1))
                .minimumScaleFactor(0.4)
                .shadow(color: st.solid ? .clear : .black.opacity(0.7), radius: st.solid ? 0 : 1.5, y: st.solid ? 0 : 1)
                .padding(.horizontal, padX * 0.6)
                .frame(width: w, height: h, alignment: frameAlignment)
                // النص العربي من اليمين لليسار، والمحاذاة البصرية نفس الأصل
                .environment(\.layoutDirection, .rightToLeft)
        }
        .frame(width: w, height: h)
        .position(x: x, y: r.midY)
    }

    // باتجاه RTL: trailing = يسار الشاشة
    private var textAlignment: TextAlignment {
        switch block.align {
        case .left: return .trailing
        case .right: return .leading
        case .center: return .center
        }
    }

    private var frameAlignment: Alignment {
        switch block.align {
        case .left: return .trailing
        case .right: return .leading
        case .center: return .center
        }
    }
}

/// رسائل هاتف اللعبة: لوحة على جنب الشاشة (نص الهاتف صغير جدًا ليترجم مكانه).
private struct PhoneMessagesPanel: View {
    let blocks: [OverlayBlock]
    let fontSize: CGFloat
    var colored = true

    var body: some View {
        VStack(alignment: .leading, spacing: fontSize * 0.5) {
            Label("الهاتف", systemImage: "iphone")
                .font(.system(size: fontSize * 0.7, weight: .bold))
                .foregroundStyle(ZoneKind.phone.color)
            ForEach(blocks) { b in
                Text(ArabicRun.attributed(b.runs, colored: colored))
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(fontSize * 0.7)
        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: fontSize * 0.8, style: .continuous))
        .environment(\.layoutDirection, .rightToLeft)
    }
}

/// كل الترجمات بمكانها فوق صورة اللعبة (آيفون أو عين وحدة بالنظارة).
struct TranslationOverlay: View {
    let overlay: [ZoneKind: [OverlayBlock]]
    let videoRect: CGRect
    let area: CGSize
    var fontScale: Double = 1
    var colored = true
    /// الحوار بفقاعة (مش مكانه).
    var bubbleSubtitles = false

    var body: some View {
        let blocks = ZoneKind.allCases
            .filter { $0 != .phone && !(bubbleSubtitles && $0 == .subtitles) }
            .flatMap { overlay[$0] ?? [] }
        let phone = overlay[.phone] ?? []
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(blocks) { b in
                InPlaceBlockView(block: b, videoRect: videoRect, fontScale: fontScale, colored: colored)
                    .transition(.opacity)
            }
            if !phone.isEmpty {
                let fs = max(9, videoRect.height * 0.026 * fontScale)
                let pw = min(area.width * 0.3, fs * 18)
                PhoneMessagesPanel(blocks: phone, fontSize: fs, colored: colored)
                    .frame(width: pw)
                    .position(x: area.width - pw / 2 - area.width * 0.02, y: area.height * 0.38)
            }
        }
        .frame(width: area.width, height: area.height)
        .animation(.easeOut(duration: 0.12), value: overlay)
        // مواقع مطلقة من يسار الشاشة مهما كانت لغة الواجهة
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// الترجمة فوق صورة الآيفون.
struct PhoneSubtitles: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    var sample: String? = nil

    var body: some View {
        GeometryReader { geo in
            let s = settings.value
            let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: geo.size)
            ZStack {
                if s.translate {
                    TranslationOverlay(overlay: engine.overlay, videoRect: vr, area: geo.size,
                                       fontScale: s.subFontScale, colored: s.colorNames,
                                       bubbleSubtitles: !s.subInPlace)
                }
                let showBubble = (s.translate && !s.subInPlace) || sample != nil
                let hasText = !engine.subtitleRuns.isEmpty || sample != nil
                if showBubble && hasText {
                    let p = SubtitlePlacement.make(area: geo.size, pos: s.subPhonePos, maxWidth: min(620, geo.size.width * 0.8))
                    SubtitleBubble(original: engine.subtitleRuns.isEmpty ? "Your translation shows here" : engine.originalLine,
                                   arabic: engine.subtitleRuns.isEmpty ? AttributedString(sample ?? "")
                                                                       : ArabicRun.attributed(engine.subtitleRuns, colored: s.colorNames),
                                   showOriginal: s.subShowOriginal,
                                   fontSize: 20 * s.subFontScale, bgOpacity: s.subBgOpacity, dub: s.dub)
                        .frame(maxWidth: p.maxWidth)
                        .position(p.center)
                        .animation(.easeOut(duration: 0.2), value: engine.arabicLine)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .allowsHitTesting(false)
    }
}

/// الترجمة داخل النظارة: بوضع 3D تنرسم لكل عين لحالها بنفس المكان.
struct GlassesSubtitles: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine

    var body: some View {
        GeometryReader { geo in
            let s = settings.value
            let sbs = s.externalMode == 0 && geo.size.width / max(geo.size.height, 1) > 3
            let eye = CGSize(width: sbs ? geo.size.width / 2 : geo.size.width, height: geo.size.height)
            HStack(spacing: 0) {
                eyeView(eye, s)
                if sbs { eyeView(eye, s) }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func eyeView(_ eye: CGSize, _ s: NovaSettings) -> some View {
        let k = s.externalMode == 0 ? s.screenScale : 1 - 2 * s.tvOverscan
        let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: eye, scale: k)
        ZStack {
            if s.translate {
                TranslationOverlay(overlay: engine.overlay, videoRect: vr, area: eye,
                                   fontScale: s.subFontScale, colored: s.colorNames, bubbleSubtitles: !s.subInPlace)
            }
            if s.translate && !s.subInPlace && !engine.subtitleRuns.isEmpty {
                let p = SubtitlePlacement.make(area: eye, pos: s.subGlassesPos, maxWidth: eye.width * 0.7)
                SubtitleBubble(original: engine.originalLine, arabic: ArabicRun.attributed(engine.subtitleRuns, colored: s.colorNames),
                               showOriginal: false, fontSize: eye.height * 0.032 * s.subFontScale,
                               bgOpacity: s.subBgOpacity)
                    .frame(maxWidth: p.maxWidth)
                    .position(p.center)
            }
        }
        .frame(width: eye.width, height: eye.height)
    }
}

// MARK: - محرر مناطق القراءة ومكان الترجمة (أثناء اللعب)

struct TranslationLayoutEditor: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @EnvironmentObject var system: SystemMonitor
    @Environment(\.dismiss) private var dismiss

    enum Mode: Hashable { case zones, phone, glasses }
    @State private var mode: Mode = .zones
    @State private var posStart: NormPoint?

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    MetalView()
                    switch mode {
                    case .zones: ZonesLiveLayer(size: geo.size)
                    case .phone: phoneLayer(geo.size)
                    case .glasses: glassesLayer(geo.size)
                    }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                if mode != .zones { bottomBar }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { engine.previewOCR = true }
        .onDisappear { engine.previewOCR = false }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $mode) {
                Text("مناطق القراءة").tag(Mode.zones)
                Text("شكل الترجمة").tag(Mode.phone)
                if system.externalDisplay != nil { Text("بالنظارة").tag(Mode.glasses) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 420)
            Spacer()
            Button { dismiss() } label: {
                Text("تم").font(.subheadline.bold()).foregroundStyle(.black)
                    .padding(.horizontal, 18).frame(height: 40)
                    .background(Theme.brandGradient, in: Capsule())
            }
        }
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $settings.value.subInPlace) {
                Text("مكان النص الأصلي").tag(true)
                Text("فقاعة").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            HStack(spacing: 16) {
                compactSlider("الحجم", $settings.value.subFontScale, 0.6...2.0)
                if !settings.value.subInPlace { compactSlider("الخلفية", $settings.value.subBgOpacity, 0...1) }
            }
            HStack(spacing: 14) {
                Toggle("لوّن الأسماء", isOn: $settings.value.colorNames).fixedSize()
                if mode == .phone && !settings.value.subInPlace {
                    Toggle("الإنجليزي كمان", isOn: $settings.value.subShowOriginal).fixedSize()
                }
                Spacer()
                if !settings.value.subInPlace {
                    Button("رجّع المكان") {
                        if mode == .phone { settings.value.subPhonePos = NormPoint(x: 0.5, y: 0.86) }
                        else { settings.value.subGlassesPos = NormPoint(x: 0.5, y: 0.8) }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .font(.caption)
            .tint(Theme.cyan)
            Text(settings.value.subInPlace
                 ? "كل نص بينترجم بمكانه فوق الإنجليزي، بنفس لون الخط والخلفية."
                 : mode == .phone ? "اسحب الفقاعة لأي مكان على الشاشة." : "اسحب الفقاعة، وشوف مكانها مباشرة جوّا النظارة.")
                .font(.caption).foregroundStyle(Theme.sub)
        }
        .padding(12)
        .frame(maxWidth: 640, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func compactSlider(_ title: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Theme.sub)
            Slider(value: v, in: range).tint(Theme.cyan).frame(minWidth: 110)
        }
    }

    // MARK: مكان الترجمة

    private func phoneLayer(_ size: CGSize) -> some View {
        ZStack {
            PhoneSubtitles(sample: settings.value.subInPlace ? nil : "هون بتظهر الترجمة العربية")
            if !settings.value.subInPlace {
                dragArea(size: size, pos: settings.value.subPhonePos) { settings.value.subPhonePos = $0 }
            }
        }
    }

    private func glassesLayer(_ size: CGSize) -> some View {
        let d = system.externalDisplay
        let sbs = d.map { Double($0.width) / Double(max($0.height, 1)) > 3 } ?? false
        let eyeAspect = d.map { CGFloat($0.width) / CGFloat(sbs ? 2 : 1) / CGFloat(max($0.height, 1)) } ?? 16.0 / 9.0
        let frame = VideoFit.rect(aspect: eyeAspect, in: CGSize(width: size.width * 0.86, height: size.height * 0.62))
        let origin = CGPoint(x: (size.width - frame.width) / 2, y: size.height * 0.14)
        let s = settings.value
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(0.55).allowsHitTesting(false)
            ZStack {
                RoundedRectangle(cornerRadius: 14).stroke(Theme.cyan, lineWidth: 1.5)
                let k = s.externalMode == 0 ? s.screenScale : 1 - 2 * s.tvOverscan
                let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: frame.size, scale: k)
                Rectangle().stroke(Theme.sub.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .frame(width: vr.width, height: vr.height)
                Text("شاشة النظارة").font(.caption2).foregroundStyle(Theme.sub)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(8)
                if s.subInPlace {
                    TranslationOverlay(overlay: engine.overlay, videoRect: vr, area: frame.size,
                                       fontScale: s.subFontScale, colored: s.colorNames)
                        .allowsHitTesting(false)
                } else {
                    let p = SubtitlePlacement.make(area: frame.size, pos: s.subGlassesPos, maxWidth: frame.width * 0.7)
                    SubtitleBubble(original: "",
                                   arabic: engine.subtitleRuns.isEmpty ? AttributedString("هون بتظهر الترجمة")
                                                                       : ArabicRun.attributed(engine.subtitleRuns, colored: s.colorNames),
                                   showOriginal: false, fontSize: max(9, frame.height * 0.032 * s.subFontScale), bgOpacity: s.subBgOpacity)
                        .frame(maxWidth: p.maxWidth)
                        .position(p.center)
                        .allowsHitTesting(false)
                    dragArea(size: frame.size, pos: s.subGlassesPos) { settings.value.subGlassesPos = $0 }
                }
            }
            .frame(width: frame.width, height: frame.height)
            .offset(x: origin.x, y: origin.y)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    /// سحب في أي مكان يحرك الفقاعة بنفس المقدار.
    private func dragArea(size: CGSize, pos: NormPoint, set: @escaping (NormPoint) -> Void) -> some View {
        Color.white.opacity(0.001)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { v in
                    let p0 = posStart ?? pos
                    posStart = p0
                    set(NormPoint(x: min(max(p0.x + v.translation.width / size.width, 0.06), 0.94),
                                  y: min(max(p0.y + v.translation.height / size.height, 0.05), 0.95)))
                }
                .onEnded { _ in posStart = nil })
            .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - الإعدادات

struct TranslationSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var names = NameGlossary.shared
    @ObservedObject private var zones = ZoneStore.shared
    @ObservedObject private var engine = StreamEngine.shared
    @ObservedObject private var gameText = GameText.shared
    @State private var memoryCount = 0

    static func seconds(_ v: Double) -> String {
        v < 0.05 ? "بدون" : String(format: "%.1f ثانية", v)
    }

    var body: some View {
        Form {
            Section {
                Picker("شكل الترجمة", selection: $settings.value.subInPlace) {
                    Text("مكان النص الأصلي").tag(true)
                    Text("فقاعة").tag(false)
                }
                .pickerStyle(.segmented)
                Toggle("لوّن أسماء الشخصيات", isOn: $settings.value.colorNames)
                VStack(alignment: .leading) {
                    Text("حجم الخط: \(Int(settings.value.subFontScale * 100))٪")
                    Slider(value: $settings.value.subFontScale, in: 0.6...2.0)
                }
                if !settings.value.subInPlace {
                    VStack(alignment: .leading) {
                        Text("خلفية الفقاعة: \(Int(settings.value.subBgOpacity * 100))٪")
                        Slider(value: $settings.value.subBgOpacity, in: 0...1)
                    }
                    Toggle("اعرض النص الإنجليزي فوق الترجمة", isOn: $settings.value.subShowOriginal)
                    Button("رجّع مكان الفقاعة للأساسي") {
                        settings.value.subPhonePos = NormPoint(x: 0.5, y: 0.86)
                        settings.value.subGlassesPos = NormPoint(x: 0.5, y: 0.8)
                    }
                }
                Toggle("الترجمة داخل النظارة", isOn: $settings.value.subtitlesOnGlasses)
            } header: {
                Text("شكل الترجمة")
            } footer: {
                Text(settings.value.subInPlace
                     ? "كل جملة بتنكتب بالعربي فوق الإنجليزي بمكانه، بنفس لون الخط والخلفية، فبتبين كأنها من اللعبة."
                     : "الحوار بفقاعة بالمكان يلي بتختاره، وباقي النصوص بمكانها.")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("سرعة القراءة: \(Int(settings.value.subReadRate)) مرة بالثانية")
                    Slider(value: $settings.value.subReadRate, in: 5...30, step: 1)
                }
                if engine.isRunning && engine.ocrRate > 0 {
                    LabeledContent("القراءة الفعلية هلق", value: "\(engine.ocrRate) مرة بالثانية")
                }
                VStack(alignment: .leading) {
                    Text("سرعة الظهور: " + (settings.value.subAppearDelay < 0.025
                                             ? "فوري"
                                             : "بعد \(Int((settings.value.subAppearDelay * 1000).rounded())) ملّي ثانية"))
                    Slider(value: $settings.value.subAppearDelay, in: 0...0.6, step: 0.05)
                }
                VStack(alignment: .leading) {
                    Text("أقل مدة على الشاشة: " + Self.seconds(settings.value.subMinShow))
                    Slider(value: $settings.value.subMinShow, in: 0...4, step: 0.1)
                }
                VStack(alignment: .leading) {
                    Text("تضل بعد ما يختفي الإنجليزي: " + Self.seconds(settings.value.subHold))
                    Slider(value: $settings.value.subHold, in: 0...5, step: 0.1)
                }
                Button("رجّع التوقيت للأساسي") {
                    settings.value.subReadRate = 30
                    settings.value.subAppearDelay = 0.1
                    settings.value.subMinShow = 1.2
                    settings.value.subHold = 0.7
                }
            } header: {
                Text("سرعة الترجمة وتوقيتها")
            } footer: {
                Text("القراءة الأسرع بتلقط الجملة أول ما تطلع، بس بتصرف بطارية أكتر وبتسخّن الجهاز شوي. «سرعة الظهور» كم لازم يثبت النص قبل ما تطلع ترجمته: فوري أسرع، والأبطأ بيمنع ترجمة نص لسا عم يطلع. الجمل يلي انترجمت قبل بتطلع فورًا دايمًا.")
            }

            Section {
                NavigationLink { ZonesSettingsView() } label: {
                    LabeledContent("مناطق القراءة",
                                   value: zones.activeTarget == .game ? zones.gameTitle : "عام")
                }
                Toggle("ترجمة نصوص الشاشة", isOn: $settings.value.translateScreenText)
            } header: {
                Text("شو بينقرا")
            } footer: {
                Text("الحوار بينترجم وبيندبلج. لما «ترجمة نصوص الشاشة» مفعّلة، بتنترجم كمان القوائم والمهام والتلميحات والرسائل بمكانها، بدون دبلجة.")
            }

            Section {
                NavigationLink { GameTextView() } label: {
                    LabeledContent("نص اللعبة (ملف الجمل)", value: gameText.stats.imported ? "جاهز" : "ما انستورد")
                }
            } footer: {
                Text("استورد ملف نص اللعبة (en-US.tsv) لتطلع الترجمة فورًا بدون ما تنتظر آبل.")
            }

            Section {
                LabeledContent("جمل محفوظة لهاللعبة", value: "\(memoryCount)")
                Button("امسح ذاكرة هاللعبة", role: .destructive) {
                    TranslationMemory.shared.clearCurrent()
                    memoryCount = 0
                }
            } header: {
                Text("ذاكرة الترجمة")
            } footer: {
                Text("كل جملة بتنترجم بتنحفظ للعبة على جهازك، وبتطلع فورًا كل مرة بعدها. ما في ترجمات رسمية للألعاب بتنزل جاهزة، فالذاكرة بتكبر لحالها وانت عم تلعب، وكلمات القوائم المعروفة مترجمة من الأساس.")
            }

            Section {
                NavigationLink { NamesView() } label: {
                    LabeledContent("أسماء الشخصيات", value: "\(names.active.count)")
                }
            } footer: {
                Text("الأسماء ما بتنترجم حرفيًا (Joy بتضل «جوي» مش «فرح»)، وكل شخصية إلها لون ثابت بالترجمة.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("تحكم الترجمة")
        .onAppear { memoryCount = TranslationMemory.shared.count }
    }
}

struct NamesView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var glossary = NameGlossary.shared
    @State private var newName = ""
    @State private var newArabic = ""
    @State private var newFemale = false

    var body: some View {
        Form {
            Section {
                Toggle("لا تترجم أسماء الشخصيات", isOn: $settings.value.protectNames)
                Toggle("اكتشف الأسماء تلقائيًا", isOn: $settings.value.autoDetectNames)
                Toggle("خلّي الأسماء بالإنجليزي متل ما هي", isOn: $settings.value.namesLatin)
                    .disabled(!settings.value.protectNames)
            } footer: {
                Text(settings.value.namesLatin
                     ? "التطبيق بيلقط اسم المتكلم (مثل «ATREUS:») وأسماء الأشخاص والأماكن من الحوار، وبيخليها بالترجمة بالإنجليزي متل ما هي (Atreus)، وبيترجم الكلام بس. الكتابة العربية تحت بتستعمل بس لنطق الاسم بالدبلجة. اضغط على اسم وقلّه «مش اسم» إذا غلط."
                     : "التطبيق بيلقط اسم المتكلم (مثل «ATREUS:») وأسماء الأشخاص والأماكن من الحوار، وبيكتبها بالعربي. عدّل الكتابة أو اضغط على اسم وقلّه «مش اسم» إذا غلط.")
            }

            Section {
                TextField("الاسم بالإنجليزي، مثل Atreus", text: $newName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                TextField("كيف بينكتب بالعربي", text: $newArabic,
                          prompt: Text(newName.isEmpty ? "كيف بينكتب بالعربي" : Transliterator.arabic(newName)))
                Toggle("شخصية أنثى", isOn: $newFemale)
                Button("أضف الاسم") {
                    glossary.add(newName, arabic: newArabic, female: newFemale)
                    newName = ""; newArabic = ""; newFemale = false
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).count < 2)
            } header: {
                Text("أضف اسم" + (glossary.gameName.map { " لـ \($0)" } ?? ""))
            }

            ForEach(glossary.keys, id: \.self) { key in
                Section {
                    ForEach(glossary.entries(key)) { e in
                        NameRow(entry: e, key: key)
                    }
                    .onDelete { idx in
                        let list = glossary.entries(key)
                        glossary.delete(idx.map { list[$0].id }, in: key)
                    }
                } header: {
                    Text(glossary.title(for: key) + (key == glossary.currentKey && key != NameGlossary.globalKey ? " · اللعبة الحالية" : ""))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("أسماء الشخصيات")
    }
}

private struct NameRow: View {
    let entry: NameEntry
    let key: String
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var glossary = NameGlossary.shared
    private static let colorNames = ["أزرق", "أصفر", "وردي", "أخضر", "بنفسجي", "برتقالي", "سماوي", "ليموني"]

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.original).font(.body.weight(.medium))
                    .foregroundStyle(settings.value.colorNames && entry.enabled ? NameColors.color(entry.colorIndex) : Theme.text)
                    .environment(\.layoutDirection, .leftToRight)
                Text(entry.enabled ? (entry.auto ? "مكتشف تلقائيًا" : (entry.female ? "أنثى" : "ذكر")) : "مش اسم: بينترجم عادي")
                    .font(.caption2).foregroundStyle(entry.auto ? Theme.cyan : Theme.muted)
            }
            Spacer()
            TextField(settings.value.namesLatin ? "نطقه بالدبلجة" : "بالعربي", text: Binding(get: { entry.arabic }, set: { v in
                var e = entry; e.arabic = v; glossary.update(e, in: key)
            }))
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 150)
            .disabled(!entry.enabled)
            Menu {
                Toggle("اسم (لا تترجمه)", isOn: Binding(get: { entry.enabled }, set: { v in
                    var e = entry; e.enabled = v; glossary.update(e, in: key)
                }))
                Toggle("شخصية أنثى", isOn: Binding(get: { entry.female }, set: { v in
                    var e = entry; e.female = v; glossary.update(e, in: key)
                }))
                Picker("لون الاسم", selection: Binding(get: { entry.colorIndex }, set: { v in
                    var e = entry; e.color = v; glossary.update(e, in: key)
                })) {
                    ForEach(0..<NameColors.palette.count, id: \.self) { i in
                        Text(Self.colorNames[i % Self.colorNames.count]).tag(i)
                    }
                }
                Button("رجّع الكتابة التلقائية") {
                    var e = entry; e.arabic = Transliterator.arabic(entry.original); glossary.update(e, in: key)
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Theme.cyan)
            }
        }
        .opacity(entry.enabled ? 1 : 0.55)
    }
}
