import AppIntents
import SwiftUI

/// أوامر تأتي من خارج الشاشة الحالية (Siri، الودجت، الروابط) وتنفذها الشاشة الرئيسية.
final class AppActions: ObservableObject {
    static let shared = AppActions()

    /// جهاز مطلوب بدء اللعب عليه فورًا (UUID nil = أول جهاز)
    @Published var pendingPlay: UUID??

    func handle(_ url: URL) {
        guard url.scheme == "novaplay" else { return }
        switch url.host {
        case "play":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value.flatMap(UUID.init(uuidString:))
            pendingPlay = .some(id)
        default:
            break
        }
    }
}

/// «يا Siri، العب على البلايستيشن»: يفتح التطبيق ويبدأ البث مباشرة (ويوقظ الجهاز إن لزم).
struct PlayOnConsoleIntent: AppIntent {
    static var title: LocalizedStringResource = "العب على البلايستيشن"
    static var description = IntentDescription("يفتح NOVA Play ويبدأ اللعب على جهازك.")
    static var openAppWhenRun = true

    @Parameter(title: "الجهاز")
    var console: ConsoleEntity?

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.shared.pendingPlay = .some(console?.id)
        return .result()
    }
}

struct NovaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayOnConsoleIntent(),
                    phrases: ["العب على \(.applicationName)",
                              "ابدأ اللعب في \(.applicationName)",
                              "Play on \(.applicationName)"],
                    shortTitle: "العب الآن",
                    systemImageName: "gamecontroller.fill")
        AppShortcut(intent: WakeConsoleIntent(),
                    phrases: ["شغّل البلايستيشن في \(.applicationName)",
                              "أيقظ البلايستيشن في \(.applicationName)",
                              "Wake my PlayStation with \(.applicationName)"],
                    shortTitle: "إيقاظ الجهاز",
                    systemImageName: "power")
    }
}
