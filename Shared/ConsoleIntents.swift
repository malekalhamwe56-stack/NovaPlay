import AppIntents
import Foundation

/// جهاز البلايستيشن كعنصر يختاره Siri والاختصارات والودجت.
struct ConsoleEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "جهاز بلايستيشن"
    static var defaultQuery = ConsoleQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ c: ConsoleRef) {
        id = c.id
        name = c.displayName
    }
}

struct ConsoleQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [ConsoleEntity] {
        SharedStore.consoles().filter { identifiers.contains($0.id) }.map(ConsoleEntity.init)
    }

    func suggestedEntities() async throws -> [ConsoleEntity] {
        SharedStore.consoles().map(ConsoleEntity.init)
    }

    func defaultResult() async -> ConsoleEntity? {
        SharedStore.consoles().first.map(ConsoleEntity.init)
    }
}

/// «يا Siri، شغّل البلايستيشن»: يوقظ الجهاز بدون فتح التطبيق.
struct WakeConsoleIntent: AppIntent {
    static var title: LocalizedStringResource = "إيقاظ البلايستيشن"
    static var description = IntentDescription("يشغّل جهاز البلايستيشن من وضع الراحة.")
    static var openAppWhenRun = false

    @Parameter(title: "الجهاز")
    var console: ConsoleEntity?

    init() {}
    init(console: ConsoleEntity?) { self.console = console }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let all = SharedStore.consoles()
        guard let target = all.first(where: { $0.id == console?.id }) ?? all.first(where: { $0.canWake }) else {
            return .result(dialog: "لا يوجد جهاز مربوط. اربط جهازك من تطبيق NOVA Play أولًا.")
        }
        guard target.canWake else {
            return .result(dialog: "هذا الجهاز مضاف عبر حساب PlayStation فقط. ابدأ اللعب من التطبيق وسيستيقظ تلقائيًا.")
        }
        let ok = await ConsoleWaker.wake(target)
        return .result(dialog: ok ? "تم إرسال أمر الإيقاظ إلى \(target.displayName)." : "تعذر الوصول إلى \(target.displayName). تأكد من الشبكة.")
    }
}
