import AppIntents
import SwiftUI
import WidgetKit

@main
struct NovaWidgetBundle: WidgetBundle {
    var body: some Widget {
        ConsoleWidget()
        WakeControl()
    }
}

// MARK: - ودجت الشاشة الرئيسية

struct ConsoleEntry: TimelineEntry {
    let date: Date
    let consoles: [ConsoleRef]
}

struct ConsoleProvider: TimelineProvider {
    func placeholder(in context: Context) -> ConsoleEntry {
        ConsoleEntry(date: .now, consoles: [ConsoleRef(id: UUID(), host: "", nickname: "PlayStation 5",
                                                       registKey: "", ps5: true, remoteHost: nil, duid: nil)])
    }

    func getSnapshot(in context: Context, completion: @escaping (ConsoleEntry) -> Void) {
        completion(ConsoleEntry(date: .now, consoles: SharedStore.consoles()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ConsoleEntry>) -> Void) {
        let entry = ConsoleEntry(date: .now, consoles: SharedStore.consoles())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(3600))))
    }
}

struct ConsoleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NovaConsole", provider: ConsoleProvider()) { entry in
            ConsoleWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(red: 0.03, green: 0.03, blue: 0.06), Color(red: 0.12, green: 0.08, blue: 0.25)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .configurationDisplayName("NOVA Play")
        .description("أيقظ البلايستيشن أو ابدأ اللعب بلمسة.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ConsoleWidgetView: View {
    let entry: ConsoleEntry
    @Environment(\.widgetFamily) private var family

    private let cyan = Color(red: 0.24, green: 0.88, blue: 1)
    private let violet = Color(red: 0.55, green: 0.36, blue: 1)

    var body: some View {
        let shown = Array(entry.consoles.prefix(family == .systemMedium ? 2 : 1))
        VStack(alignment: .leading, spacing: 8) {
            Text("NOVA PLAY").font(.caption2.weight(.heavy)).foregroundStyle(cyan)
            if shown.isEmpty {
                Spacer()
                Text("اربط جهازك من التطبيق").font(.footnote).foregroundStyle(.white.opacity(0.8))
                Spacer()
            } else {
                ForEach(shown) { c in row(c) }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func row(_ c: ConsoleRef) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(c.displayName).font(.subheadline.bold()).foregroundStyle(.white).lineLimit(1)
            HStack(spacing: 6) {
                if c.canWake {
                    Button(intent: WakeConsoleIntent(console: ConsoleEntity(c))) {
                        Label("إيقاظ", systemImage: "power").font(.caption.bold()).frame(maxWidth: .infinity)
                    }
                    .tint(violet)
                }
                Link(destination: NovaLinks.play(c.id)) {
                    Label("العب", systemImage: "play.fill").font(.caption.bold())
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(cyan, in: Capsule())
                        .foregroundStyle(.black)
                }
            }
        }
    }
}

// MARK: - زر مركز التحكم وشاشة القفل

struct WakeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NovaWakeControl") {
            ControlWidgetButton(action: WakeConsoleIntent()) {
                Label("إيقاظ البلايستيشن", systemImage: "gamecontroller.fill")
            }
        }
        .displayName("إيقاظ البلايستيشن")
        .description("يشغّل جهازك من وضع الراحة.")
    }
}
