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
    var arabic: String
    var showOriginal: Bool
    var fontSize: CGFloat
    var bgOpacity: Double
    var dub = false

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

/// يحسب مكان الفقاعة: إما المكان الذي اختاره اللاعب، أو فوق النص الإنجليزي بالضبط.
private struct SubtitlePlacement {
    var center: CGPoint
    var minWidth: CGFloat
    var maxWidth: CGFloat

    static func make(area: CGSize, videoRect: CGRect, pos: NormPoint, cover: Bool, box: CGRect, maxWidth: CGFloat) -> SubtitlePlacement {
        if cover, box.width > 0, videoRect.width > 0 {
            let b = VideoFit.map(box, into: videoRect)
            return SubtitlePlacement(center: CGPoint(x: b.midX, y: b.midY),
                                     minWidth: min(b.width, area.width * 0.95),
                                     maxWidth: min(max(b.width + 40, maxWidth), area.width * 0.95))
        }
        let x = min(max(pos.x, 0.06), 0.94) * area.width
        let y = min(max(pos.y, 0.05), 0.95) * area.height
        return SubtitlePlacement(center: CGPoint(x: x, y: y), minWidth: 0, maxWidth: maxWidth)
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
            let text = engine.arabicLine.isEmpty ? (sample ?? "") : engine.arabicLine
            if (s.translate || s.dub || sample != nil) && !text.isEmpty {
                let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: geo.size)
                let p = SubtitlePlacement.make(area: geo.size, videoRect: vr, pos: s.subPhonePos, cover: s.subCoverOriginal,
                                               box: engine.originalBox, maxWidth: min(620, geo.size.width * 0.8))
                SubtitleBubble(original: engine.arabicLine.isEmpty ? "Your translation shows here" : engine.originalLine,
                               arabic: text, showOriginal: s.subShowOriginal && !s.subCoverOriginal,
                               fontSize: 20 * s.subFontScale, bgOpacity: s.subCoverOriginal ? max(s.subBgOpacity, 0.92) : s.subBgOpacity,
                               dub: s.dub)
                    .frame(minWidth: p.minWidth, maxWidth: p.maxWidth)
                    .position(p.center)
                    .animation(.easeOut(duration: 0.2), value: engine.arabicLine)
            }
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
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func eyeView(_ eye: CGSize, _ s: NovaSettings) -> some View {
        ZStack {
            if !engine.arabicLine.isEmpty {
                let k = s.externalMode == 0 ? s.screenScale : 1 - 2 * s.tvOverscan
                let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: eye, scale: k)
                let p = SubtitlePlacement.make(area: eye, videoRect: vr, pos: s.subGlassesPos, cover: s.subCoverOriginal,
                                               box: engine.originalBox, maxWidth: eye.width * 0.7)
                SubtitleBubble(original: engine.originalLine, arabic: engine.arabicLine,
                               showOriginal: false, fontSize: eye.height * 0.032 * s.subFontScale,
                               bgOpacity: s.subCoverOriginal ? max(s.subBgOpacity, 0.92) : s.subBgOpacity)
                    .frame(minWidth: p.minWidth, maxWidth: p.maxWidth)
                    .position(p.center)
            }
        }
        .frame(width: eye.width, height: eye.height)
    }
}

// MARK: - محرر منطقة القراءة ومكان الترجمة

struct TranslationLayoutEditor: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @EnvironmentObject var system: SystemMonitor
    @ObservedObject private var profiles = GameProfiles.shared
    @Environment(\.dismiss) private var dismiss

    enum Mode: Hashable { case region, phone, glasses }
    @State private var mode: Mode = .region
    @State private var start: NormRect?
    @State private var posStart: NormPoint?
    @State private var scanAll = false
    @State private var saved = false

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    MetalView()
                    switch mode {
                    case .region: regionLayer(geo.size)
                    case .phone: phoneLayer(geo.size)
                    case .glasses: glassesLayer(geo.size)
                    }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { engine.previewOCR = true }
        .onDisappear {
            engine.previewOCR = false
            engine.ocrRegionOverride = nil
        }
        .onChange(of: scanAll) { engine.ocrRegionOverride = scanAll ? .full : nil }
    }

    // MARK: الشريط العلوي والسفلي

    private var topBar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $mode) {
                Text("منطقة القراءة").tag(Mode.region)
                Text("مكانها على الآيفون").tag(Mode.phone)
                if system.externalDisplay != nil { Text("مكانها بالنظارة").tag(Mode.glasses) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 460)
            Spacer()
            if profiles.currentTitleID?.isEmpty == false {
                Button(saved ? "انحفظ ✓" : "احفظ للعبة") { profiles.saveCurrent(); saved = true }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: 40)
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            Button { dismiss() } label: {
                Text("تم").font(.subheadline.bold()).foregroundStyle(.black)
                    .padding(.horizontal, 18).frame(height: 40)
                    .background(Theme.brandGradient, in: Capsule())
            }
        }
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch mode {
            case .region:
                HStack(spacing: 8) {
                    preset("أسفل الشاشة", .bottom)
                    preset("كل الشاشة", .full)
                    Toggle(isOn: $scanAll) {
                        Label("اختار من النصوص", systemImage: "text.viewfinder").font(.caption.weight(.semibold))
                    }
                    .toggleStyle(.button)
                    .tint(Theme.cyan)
                }
                Text(scanAll ? "اضغط على النص الأخضر يلي بدك تترجمه، فبتصير المنطقة حوله."
                             : "اسحب المستطيل لتحركه، واسحب الزوايا لتغيّر حجمه. المربعات الخضرا هي النص يلي عم ينقرا هلق.")
                    .font(.caption).foregroundStyle(Theme.sub)
                if let line = engine.ocrPreview.first?.text, !scanAll {
                    Text("عم يقرأ: " + engine.ocrPreview.map(\.text).joined(separator: " "))
                        .font(.caption2).foregroundStyle(Theme.mint).lineLimit(2)
                        .accessibilityLabel("النص المقروء \(line)")
                }
            case .phone, .glasses:
                HStack(spacing: 16) {
                    compactSlider("الحجم", $settings.value.subFontScale, 0.6...2.0)
                    compactSlider("الخلفية", $settings.value.subBgOpacity, 0...1)
                }
                HStack(spacing: 14) {
                    Toggle("فوق النص الأصلي", isOn: $settings.value.subCoverOriginal).fixedSize()
                    if mode == .phone { Toggle("الإنجليزي كمان", isOn: $settings.value.subShowOriginal).fixedSize() }
                    Spacer()
                    Button("رجّع المكان") {
                        if mode == .phone { settings.value.subPhonePos = NormPoint(x: 0.5, y: 0.86) }
                        else { settings.value.subGlassesPos = NormPoint(x: 0.5, y: 0.8) }
                    }
                    .font(.caption.weight(.semibold))
                }
                .font(.caption)
                .tint(Theme.cyan)
                Text(settings.value.subCoverOriginal
                     ? "الترجمة بتنحط مكان النص الإنجليزي بالضبط وبتغطيه."
                     : mode == .phone ? "اسحب الترجمة لأي مكان على الشاشة." : "اسحب الترجمة، وشوف مكانها مباشرة جوّا النظارة.")
                    .font(.caption).foregroundStyle(Theme.sub)
            }
        }
        .padding(12)
        .frame(maxWidth: 640, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func preset(_ title: String, _ r: NormRect) -> some View {
        Button(title) { scanAll = false; settings.value.ocrRegion = r }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(settings.value.ocrRegion == r ? Theme.cyan : .gray)
    }

    private func compactSlider(_ title: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Theme.sub)
            Slider(value: v, in: range).tint(Theme.cyan).frame(minWidth: 110)
        }
    }

    // MARK: منطقة القراءة

    private func regionLayer(_ size: CGSize) -> some View {
        let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: size)
        let r = settings.value.ocrRegion
        let rect = VideoFit.map(r.cg, into: vr)
        return ZStack {
            if !scanAll {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: size))
                    p.addRect(rect)
                }
                .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
            }

            ForEach(Array(engine.ocrPreview.enumerated()), id: \.offset) { _, line in
                let b = VideoFit.map(line.box, into: vr)
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Theme.mint, lineWidth: scanAll ? 2.5 : 1.5)
                    .background(Theme.mint.opacity(scanAll ? 0.18 : 0.05))
                    .frame(width: b.width + 8, height: b.height + 6)
                    .position(x: b.midX, y: b.midY)
                    .onTapGesture {
                        guard scanAll else { return }
                        snap(to: line.box)
                    }
                    .allowsHitTesting(scanAll)
            }

            if !scanAll {
                Rectangle()
                    .stroke(Theme.cyan, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .background(Color.white.opacity(0.001))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .gesture(DragGesture()
                        .onChanged { v in
                            let s0 = start ?? r
                            start = s0
                            settings.value.ocrRegion = NormRect(x: s0.x + v.translation.width / vr.width,
                                                                y: s0.y + v.translation.height / vr.height,
                                                                w: s0.w, h: s0.h).clamped()
                        }
                        .onEnded { _ in start = nil })

                ForEach(0..<4, id: \.self) { corner in
                    let pt = CGPoint(x: corner % 2 == 0 ? rect.minX : rect.maxX, y: corner < 2 ? rect.minY : rect.maxY)
                    Circle()
                        .fill(Theme.cyan)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .position(pt)
                        .gesture(DragGesture()
                            .onChanged { v in resize(corner, v.translation, vr, r) }
                            .onEnded { _ in start = nil })
                }
            }
        }
    }

    private func resize(_ corner: Int, _ t: CGSize, _ vr: CGRect, _ r: NormRect) {
        let s0 = start ?? r
        start = s0
        let dx = t.width / vr.width, dy = t.height / vr.height
        var left = s0.x, right = s0.x + s0.w, top = s0.y, bottom = s0.y + s0.h
        if corner % 2 == 0 { left = min(max(0, s0.x + dx), right - 0.08) } else { right = max(min(1, right + dx), left + 0.08) }
        if corner < 2 { top = min(max(0, s0.y + dy), bottom - 0.06) } else { bottom = max(min(1, bottom + dy), top + 0.06) }
        settings.value.ocrRegion = NormRect(x: left, y: top, w: right - left, h: bottom - top)
    }

    /// المنطقة حول السطر المختار، أعرض شوي لتلقط الجمل الأطول.
    private func snap(to box: CGRect) {
        let w = max(box.width + 0.1, 0.6)
        let h = box.height * 3.2 + 0.04
        let cx = box.midX, cy = box.midY
        settings.value.ocrRegion = NormRect(x: cx - w / 2, y: cy - h / 2, w: w, h: h).clamped()
        scanAll = false
    }

    // MARK: مكان الترجمة

    private func phoneLayer(_ size: CGSize) -> some View {
        ZStack {
            PhoneSubtitles(sample: "هون بتظهر الترجمة العربية")
            if !settings.value.subCoverOriginal {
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
                let p = SubtitlePlacement.make(area: frame.size, videoRect: vr, pos: s.subGlassesPos, cover: s.subCoverOriginal,
                                               box: engine.originalBox.width > 0 ? engine.originalBox : CGRect(x: 0.3, y: 0.82, width: 0.4, height: 0.06),
                                               maxWidth: frame.width * 0.7)
                SubtitleBubble(original: "", arabic: engine.arabicLine.isEmpty ? "هون بتظهر الترجمة" : engine.arabicLine,
                               showOriginal: false, fontSize: max(9, frame.height * 0.032 * s.subFontScale), bgOpacity: s.subBgOpacity)
                    .frame(minWidth: p.minWidth, maxWidth: p.maxWidth)
                    .position(p.center)
                    .allowsHitTesting(false)
                if !s.subCoverOriginal {
                    dragArea(size: frame.size, pos: s.subGlassesPos) { settings.value.subGlassesPos = $0 }
                }
            }
            .frame(width: frame.width, height: frame.height)
            .offset(x: origin.x, y: origin.y)
        }
    }

    /// سحب في أي مكان يحرك الترجمة بنفس المقدار.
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
    }
}

// MARK: - الإعدادات

struct TranslationSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var names = NameGlossary.shared

    var body: some View {
        Form {
            Section {
                Picker("منطقة القراءة", selection: Binding(
                    get: { settings.value.ocrRegion == .bottom ? 0 : settings.value.ocrRegion == .full ? 1 : 2 },
                    set: { if $0 == 0 { settings.value.ocrRegion = .bottom } else if $0 == 1 { settings.value.ocrRegion = .full } })) {
                    Text("أسفل الشاشة").tag(0)
                    Text("كل الشاشة").tag(1)
                    if settings.value.ocrRegion != .bottom && settings.value.ocrRegion != .full { Text("مخصصة").tag(2) }
                }
            } header: {
                Text("من وين تنقرا الترجمة")
            } footer: {
                Text("لتحدد المنطقة بالضبط وتشوف النص يلي عم ينقرا، افتح «تحكم الترجمة» من لوحة التحكم أثناء اللعب.")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("حجم الخط: \(Int(settings.value.subFontScale * 100))٪")
                    Slider(value: $settings.value.subFontScale, in: 0.6...2.0)
                }
                VStack(alignment: .leading) {
                    Text("خلفية الترجمة: \(Int(settings.value.subBgOpacity * 100))٪")
                    Slider(value: $settings.value.subBgOpacity, in: 0...1)
                }
                Toggle("اعرض النص الإنجليزي فوق الترجمة", isOn: $settings.value.subShowOriginal)
                Toggle("حط الترجمة فوق النص الأصلي مكانه", isOn: $settings.value.subCoverOriginal)
                Toggle("الترجمة داخل النظارة", isOn: $settings.value.subtitlesOnGlasses)
                Button("رجّع مكان الترجمة للأساسي") {
                    settings.value.subPhonePos = NormPoint(x: 0.5, y: 0.86)
                    settings.value.subGlassesPos = NormPoint(x: 0.5, y: 0.8)
                }
            } header: {
                Text("شكل الترجمة ومكانها")
            }

            Section {
                NavigationLink { NamesView() } label: {
                    LabeledContent("أسماء الشخصيات", value: "\(names.active.count)")
                }
            } footer: {
                Text("الأسماء ما بتنترجم حرفيًا (Joy بتضل «جوي» مش «فرح»)، واسم المتكلم بينكتب قبل الجملة.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("تحكم الترجمة")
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
            } footer: {
                Text("التطبيق بيلقط اسم المتكلم (مثل «ATREUS:») وأسماء الأشخاص والأماكن من الحوار، وبيكتبها بالعربي. عدّل الكتابة أو اضغط على اسم وقلّه «مش اسم» إذا غلط.")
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
    @ObservedObject private var glossary = NameGlossary.shared

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.original).font(.body.weight(.medium))
                    .environment(\.layoutDirection, .leftToRight)
                Text(entry.enabled ? (entry.auto ? "مكتشف تلقائيًا" : (entry.female ? "أنثى" : "ذكر")) : "مش اسم: بينترجم عادي")
                    .font(.caption2).foregroundStyle(entry.auto ? Theme.cyan : Theme.muted)
            }
            Spacer()
            TextField("بالعربي", text: Binding(get: { entry.arabic }, set: { v in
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
