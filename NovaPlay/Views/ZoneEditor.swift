import SwiftUI

// ───────────────────────────────────────────────────────────────
//  تعديل مناطق القراءة: مستطيلات ملونة فوق صورة اللعبة،
//  المس منطقة لتحديدها، اسحبها لتنقلها، وغيّر حجمها من زاويتها السفلية اليمنى.
// ───────────────────────────────────────────────────────────────

struct ZoneSelection: Equatable {
    var kind: ZoneKind
    var index: Int
}

/// المستطيلات نفسها (تنرسم فوق صورة حية أو آخر صورة من اللعبة).
struct ZoneCanvas: View {
    @Binding var layout: ZoneLayout
    @Binding var selection: ZoneSelection?
    let videoRect: CGRect
    var compact = false
    var onCommit: () -> Void = {}

    @State private var dragStart: NormRect?

    private struct Item: Identifiable {
        let id: String
        let kind: ZoneKind
        let index: Int
        let rect: NormRect
    }

    private var items: [Item] {
        var list: [Item] = []
        for z in layout.zones where z.enabled && z.kind != .screen {
            for (i, r) in z.rects.enumerated() {
                list.append(Item(id: "\(z.kind.rawValue)-\(i)", kind: z.kind, index: i, rect: r))
            }
        }
        // المحدد فوق الكل
        if let s = selection, let i = list.firstIndex(where: { $0.kind == s.kind && $0.index == s.index }) {
            list.append(list.remove(at: i))
        }
        return list
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { selection = nil }
            ForEach(items) { item in
                zoneView(item)
            }
            if let s = selection, let item = items.first(where: { $0.kind == s.kind && $0.index == s.index }) {
                resizeHandle(item)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func zoneView(_ item: Item) -> some View {
        let r = VideoFit.map(item.rect.cg, into: videoRect)
        let selected = selection == ZoneSelection(kind: item.kind, index: item.index)
        let c = item.kind.color
        let badge: CGFloat = compact ? 15 : 20
        let solidLine = selected || item.kind == .subtitles
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(c.opacity(selected ? 0.2 : 0.07))
            Rectangle().stroke(c, style: StrokeStyle(lineWidth: selected ? 2.5 : 1.5, dash: solidLine ? [] : [5, 4]))
            HStack(spacing: 3) {
                Image(systemName: item.kind.icon)
                    .font(.system(size: badge * 0.55, weight: .bold))
                if selected || item.kind == .subtitles {
                    Text(item.kind.title)
                        .font(.system(size: badge * 0.58, weight: .bold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 4)
            .frame(height: badge)
            .background(c, in: RoundedRectangle(cornerRadius: 3))
            .environment(\.layoutDirection, .rightToLeft)
        }
        .frame(width: max(r.width, 4), height: max(r.height, 4))
        .contentShape(Rectangle())
        .position(x: r.midX, y: r.midY)
        .onTapGesture { selection = ZoneSelection(kind: item.kind, index: item.index) }
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { v in
                if !selected { selection = ZoneSelection(kind: item.kind, index: item.index) }
                let s0 = dragStart ?? item.rect
                dragStart = s0
                set(item, NormRect(x: s0.x + v.translation.width / max(videoRect.width, 1),
                                   y: s0.y + v.translation.height / max(videoRect.height, 1),
                                   w: s0.w, h: s0.h).clampedLoose())
            }
            .onEnded { _ in dragStart = nil; onCommit() })
    }

    private func resizeHandle(_ item: Item) -> some View {
        let r = VideoFit.map(item.rect.cg, into: videoRect)
        let size: CGFloat = compact ? 16 : 24
        return RoundedRectangle(cornerRadius: 4)
            .fill(item.kind.color)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white, lineWidth: 1.5))
            .frame(width: size, height: size)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(x: r.maxX, y: r.maxY)
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    let s0 = dragStart ?? item.rect
                    dragStart = s0
                    let w = min(max(0.04, s0.w + v.translation.width / max(videoRect.width, 1)), 1 - s0.x)
                    let h = min(max(0.03, s0.h + v.translation.height / max(videoRect.height, 1)), 1 - s0.y)
                    set(item, NormRect(x: s0.x, y: s0.y, w: w, h: h))
                }
                .onEnded { _ in dragStart = nil; onCommit() })
    }

    private func set(_ item: Item, _ rect: NormRect) {
        guard let zi = layout.zones.firstIndex(where: { $0.kind == item.kind }),
              layout.zones[zi].rects.indices.contains(item.index) else { return }
        layout.zones[zi].rects[item.index] = rect
    }
}

/// شريط الاختيار المشترك: لعبة/عام، والإعداد الجاهز.
private struct ZoneTargetPicker: View {
    @ObservedObject var store: ZoneStore
    @Binding var target: ZoneStore.Target

    var body: some View {
        if store.hasGame {
            Picker("", selection: $target) {
                Text(store.gameTitle).tag(ZoneStore.Target.game)
                Text("عام").tag(ZoneStore.Target.general)
            }
            .pickerStyle(.segmented)
        } else {
            Menu {
                ForEach(GamePreset.all) { p in
                    Button(p.title) { store.chosenPresetID = p.id; target = .game }
                }
            } label: {
                Label("اختار لعبتك (ما انعرفت تلقائيًا)", systemImage: "gamecontroller")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }
}

// MARK: - أثناء اللعب: فوق الصورة الحية

struct ZonesLiveLayer: View {
    let size: CGSize
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @ObservedObject private var store = ZoneStore.shared
    @State private var target: ZoneStore.Target = .general
    @State private var layout: ZoneLayout = .general
    @State private var selection: ZoneSelection?
    @State private var loaded = false

    var body: some View {
        let vr = VideoFit.rect(aspect: VideoFit.aspect(engine.stats), in: size)
        ZStack(alignment: .bottom) {
            // النص يلي عم ينقرا هلق
            ForEach(Array(engine.ocrPreview.enumerated()), id: \.offset) { _, line in
                let b = VideoFit.map(line.box, into: vr)
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.white.opacity(0.5), lineWidth: 1)
                    .frame(width: b.width + 6, height: b.height + 4)
                    .position(x: b.midX, y: b.midY)
                    .allowsHitTesting(false)
            }
            ZoneCanvas(layout: $layout, selection: $selection, videoRect: vr, onCommit: commit)
            panel
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
        .frame(width: size.width, height: size.height)
        .environment(\.layoutDirection, .leftToRight)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            target = store.activeTarget
            layout = store.layout(for: target)
        }
        .onChange(of: target) { layout = store.layout(for: target); selection = nil }
        .onChange(of: store.chosenPresetID) { layout = store.layout(for: target) }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZoneTargetPicker(store: store, target: $target).frame(maxWidth: 380)
                if target == .game && store.hasGame {
                    Toggle("المناطق الجاهزة", isOn: $settings.value.usePresetZones)
                        .fixedSize()
                        .font(.caption.weight(.semibold))
                        .tint(Theme.cyan)
                }
                Spacer()
                if target == .game && store.hasCustom {
                    Button("رجّع الجاهز") {
                        store.resetGame()
                        layout = store.layout(for: .game)
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ZoneKind.allCases) { k in chip(k) }
                }
            }
            if let s = selection {
                HStack(spacing: 10) {
                    Label(s.kind.title, systemImage: s.kind.icon).font(.caption.weight(.bold)).foregroundStyle(s.kind.color)
                    Button("+ مربع تاني") { addRect(s.kind) }.font(.caption.weight(.semibold))
                    if (layout.zone(s.kind)?.rects.count ?? 0) > 1 {
                        Button("احذف هالمربع", role: .destructive) { removeRect(s) }.font(.caption.weight(.semibold))
                    }
                }
            }
            Text("المس منطقة لتحديدها؛ اسحبها لتنقلها، وغيّر حجمها من زاويتها السفلية اليمنى. المربعات البيضا هي النص يلي عم ينقرا هلق.")
                .font(.caption2).foregroundStyle(Theme.sub)
                .environment(\.layoutDirection, .rightToLeft)
        }
        .padding(12)
        .frame(maxWidth: 720, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func chip(_ k: ZoneKind) -> some View {
        let on = layout.isOn(k)
        return Button {
            guard k != .subtitles, let i = layout.zones.firstIndex(where: { $0.kind == k }) else { return }
            layout.zones[i].enabled.toggle()
            if !layout.zones[i].enabled, selection?.kind == k { selection = nil }
            if k == .screen && layout.zones[i].enabled { settings.value.translateScreenText = true }
            commit()
        } label: {
            Label(k.title, systemImage: k.icon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(on ? Color.black : Theme.sub)
                .padding(.horizontal, 8).frame(height: 28)
                .background(on ? k.color : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func addRect(_ k: ZoneKind) {
        guard let i = layout.zones.firstIndex(where: { $0.kind == k }), let last = layout.zones[i].rects.last else { return }
        var r = last
        r.x = min(r.x + 0.05, 1 - r.w); r.y = min(r.y + 0.05, 1 - r.h)
        layout.zones[i].rects.append(r)
        selection = ZoneSelection(kind: k, index: layout.zones[i].rects.count - 1)
        commit()
    }

    private func removeRect(_ s: ZoneSelection) {
        guard let i = layout.zones.firstIndex(where: { $0.kind == s.kind }), layout.zones[i].rects.count > 1,
              layout.zones[i].rects.indices.contains(s.index) else { return }
        layout.zones[i].rects.remove(at: s.index)
        selection = nil
        commit()
    }

    private func commit() {
        store.save(layout, for: target)
        if target == .game { settings.value.usePresetZones = true }
    }
}

// MARK: - من الإعدادات: فوق آخر صورة من اللعبة

struct ZonesSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var store = ZoneStore.shared
    @State private var target: ZoneStore.Target = .general
    @State private var layout: ZoneLayout = .general
    @State private var selection: ZoneSelection?
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                ZoneTargetPicker(store: store, target: $target)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }

            if target == .game && store.hasGame {
                Section {
                    Toggle("استخدام المناطق الجاهزة (موصى به)", isOn: $settings.value.usePresetZones)
                        .tint(Theme.rose)
                } header: {
                    Text(store.preset != nil ? "الإعداد الجاهز لـ \(store.preset!.title)" : "إعداد \(store.gameTitle)")
                } footer: {
                    Text("جاهز بمجرد اختيار اللعبة. تُقرأ الترجمة منفصلة عن سطر المهمة والإشعارات والتلميحات والهاتف. الدبلجة تنطق الترجمة فقط.")
                }
            }

            Section {
                preview
                    .listRowInsets(EdgeInsets())
            } footer: {
                Text("المس منطقة لتحديدها؛ اسحبها لنقلها وغيّر حجمها من زاويتها السفلية اليمنى. الصورة في الخلفية هي آخر إطار من PS5.")
            }

            Section {
                ForEach(ZoneKind.allCases) { k in zoneRow(k) }
            } header: {
                Text("المناطق")
            } footer: {
                Text("تُترجم المناطق غير الترجمة عندما يكون «ترجمة نصوص الشاشة» مفعّلًا؛ ولا يُنطق أي منها.")
            }

            Section {
                Toggle("ترجمة نصوص الشاشة", isOn: $settings.value.translateScreenText)
                    .tint(Theme.cyan)
            }

            if target == .game, let tip = store.preset?.speakerTip {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("فعّل أسماء المتحدثين", systemImage: "person.wave.2.fill")
                            .font(.headline)
                        Text(tip)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundStyle(Theme.amber)
                            .environment(\.layoutDirection, .leftToRight)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text("يظهر اسم المتحدث في الترجمة؛ فتمنح الدبلجة كل شخصية لونها وصوتها ولا تخلط بين الشخصيات.")
                            .font(.caption).foregroundStyle(Theme.sub)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("فعّله في اللعبة")
                }
            }

            if target == .game && store.hasCustom {
                Section {
                    Button("رجّع المناطق الجاهزة", role: .destructive) {
                        store.resetGame()
                        layout = store.layout(for: .game)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("منطقة القراءة")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            target = store.hasGame ? .game : .general
            layout = store.layout(for: target)
        }
        .onChange(of: target) { layout = store.layout(for: target); selection = nil }
        .onChange(of: store.chosenPresetID) { layout = store.layout(for: target) }
    }

    private var preview: some View {
        GeometryReader { geo in
            let rect = CGRect(origin: .zero, size: geo.size)
            ZStack {
                if let img = store.lastFrame {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                } else {
                    Theme.cardHi
                    Text("بتظهر هون آخر صورة من اللعبة بعد ما تلعب")
                        .font(.caption).foregroundStyle(Theme.sub)
                }
                ZoneCanvas(layout: $layout, selection: $selection, videoRect: rect, compact: true) {
                    store.save(layout, for: target)
                    if target == .game { settings.value.usePresetZones = true }
                }
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func zoneRow(_ k: ZoneKind) -> some View {
        HStack(spacing: 12) {
            Image(systemName: k.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(k.color)
                .frame(width: 34, height: 34)
                .background(k.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(k.title).font(.body.weight(.semibold))
                Text(k.detail).font(.caption).foregroundStyle(Theme.sub)
            }
            Spacer(minLength: 8)
            if k == .subtitles {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(k.color)
            } else {
                Toggle("", isOn: Binding(
                    get: { layout.isOn(k) },
                    set: { v in
                        guard let i = layout.zones.firstIndex(where: { $0.kind == k }) else { return }
                        layout.zones[i].enabled = v
                        if !v, selection?.kind == k { selection = nil }
                        store.save(layout, for: target)
                    }))
                .labelsHidden()
                .tint(k.color)
            }
        }
        .listRowBackground(selection?.kind == k ? k.color.opacity(0.12) : Theme.card)
        .contentShape(Rectangle())
        .onTapGesture {
            if layout.isOn(k) && k != .screen { selection = ZoneSelection(kind: k, index: 0) }
        }
    }
}
