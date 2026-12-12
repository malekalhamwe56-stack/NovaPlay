import Foundation
import Translation
import UIKit

// ───────────────────────────────────────────────────────────────
//  الترجمة المسبقة بالخلفية لنص اللعبة (GameText) عبر إطار Translation من آبل بدون واجهة.
//  وضعين:
//   • «تجهيز كامل» (زر بالإعدادات): بيترجم كل الجمل بالترتيب (واجهة ← حوار ← باقي)،
//     بس والجهاز موصول بالشاحن (إلا إذا السماح بدونه)، وبدون وضع توفير الطاقة، وبدون سخونة.
//   • «أثناء اللعب»: بيترجم بس الأسطر القريبة من السطر الحالي (الأولوية 0)، وبيوقف لما الترجمة الحية تشتغل.
// ───────────────────────────────────────────────────────────────

final class GameTextTranslator: ObservableObject {
    static let shared = GameTextTranslator()

    enum State: Equatable {
        case idle
        case running
        case waiting(String)
        case needLanguage
        case finished
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var doneThisRun = 0
    @Published private(set) var perMinute = 0

    private let lock = NSLock()
    private var bulk = false
    private var streaming = false
    private var liveBusy = 0
    private var task: Task<Void, Never>?
    private var stamps: [(at: Date, n: Int)] = []

    // MARK: تحكم (من أي خيط)

    var isBulkOn: Bool {
        lock.lock(); defer { lock.unlock() }
        return bulk
    }

    func setBulk(_ on: Bool) {
        lock.lock(); bulk = on; lock.unlock()
        if on {
            GameText.shared.syncMode()
            DispatchQueue.main.async {
                self.doneThisRun = 0
                self.perMinute = 0
                UIApplication.shared.isIdleTimerDisabled = true
            }
            clearStamps()
            ensureRunning()
        } else {
            DispatchQueue.main.async {
                if self.state != .finished && self.state != .needLanguage { self.state = .idle }
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    /// يشتغل مع بث اللعبة: بيجهّز الأسطر القريبة من يلي عم تنقرا.
    func setStreaming(_ on: Bool) {
        lock.lock(); streaming = on; lock.unlock()
        if on, GameText.shared.hasDB { ensureRunning() }
    }

    /// الترجمة الحية عم تستعمل آبل: منعطيها الأولوية.
    func liveBegin() {
        lock.lock(); liveBusy += 1; lock.unlock()
    }

    func liveEnd() {
        lock.lock(); liveBusy = max(0, liveBusy - 1); lock.unlock()
    }

    private func wants() -> (bulk: Bool, streaming: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (bulk, streaming)
    }

    private func liveBusyNow() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return liveBusy > 0
    }

    private func clearStamps() {
        lock.lock(); stamps = []; lock.unlock()
    }

    private func clearTask() {
        lock.lock(); task = nil; lock.unlock()
    }

    private func ensureRunning() {
        lock.lock()
        let already = task != nil
        if !already {
            task = Task.detached(priority: .utility) { [weak self] in
                await self?.run()
            }
        }
        lock.unlock()
    }

    private func publish(_ s: State) {
        DispatchQueue.main.async { if self.state != s { self.state = s } }
    }

    // نسجّل سرعة الترجمة (سطر بالدقيقة) على آخر دقيقتين
    private func recordSpeed(_ n: Int) {
        lock.lock()
        let now = Date()
        stamps.append((at: now, n: n))
        stamps.removeAll { now.timeIntervalSince($0.at) > 120 }
        let first = stamps.first?.at ?? now
        let span = max(now.timeIntervalSince(first), 20)
        let total = stamps.reduce(0) { $0 + $1.n }
        lock.unlock()
        let rate = Int((Double(total) / span * 60).rounded())
        DispatchQueue.main.async {
            self.doneThisRun += n
            self.perMinute = rate
        }
    }

    // MARK: الحلقة

    private static func makeSession() async -> TranslationSession? {
        let en = Locale.Language(identifier: "en")
        let ar = Locale.Language(identifier: "ar")
        let status = await LanguageAvailability().status(from: en, to: ar)
        guard status == .installed else { return nil }
        return TranslationSession(installedSource: en, target: ar)
    }

    /// nil = مسموح. غير هيك: سبب الانتظار.
    @MainActor
    private static func bulkGate() -> String? {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "وضع توفير الطاقة شغّال" }
        let th = ProcessInfo.processInfo.thermalState
        if th == .serious || th == .critical { return "الجهاز سخن، عم نستنى يبرد" }
        if !AppSettings.shared.current.gameTextOnBattery {
            UIDevice.current.isBatteryMonitoringEnabled = true
            let b = UIDevice.current.batteryState
            if b != .charging && b != .full { return "وصّل الشاحن لنكمّل" }
        }
        return nil
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func run() async {
        defer { clearTask() }
        guard let session = await Self.makeSession() else {
            if wants().bulk {
                setBulk(false)
                publish(.needLanguage)
            }
            return
        }
        var failedBatches = 0
        while !Task.isCancelled {
            let w = wants()
            if !w.bulk && !w.streaming { break }
            let store = GameText.shared
            if !store.canLookup { await pause(1.0); continue }
            if liveBusyNow() { await pause(0.4); continue }

            var allowBulk = false
            if w.bulk {
                if let reason = await Self.bulkGate() {
                    publish(.waiting(reason))
                } else {
                    allowBulk = true
                }
            }
            let prefetchOK = w.streaming && AppSettings.shared.current.gameTextOn
            if !allowBulk && !prefetchOK { await pause(3.0); continue }

            let batch = store.nextBatch(limit: allowBulk ? 40 : 12, prefetchOnly: !allowBulk)
            if batch.isEmpty {
                if allowBulk {
                    setBulk(false)
                    publish(.finished)
                    break
                }
                await pause(1.5)
                continue
            }
            if allowBulk { publish(.running) }
            let ok = await translate(batch, session: session)
            if ok {
                failedBatches = 0
            } else {
                failedBatches += 1
                if failedBatches >= 3 {
                    // غالبًا اللغة انحذفت أو الخدمة واقفة
                    if w.bulk { setBulk(false) }
                    publish(.needLanguage)
                    break
                }
                await pause(2.0)
            }
        }
        if !wants().bulk {
            DispatchQueue.main.async {
                if self.state == .running { self.state = .idle }
            }
        }
    }

    private struct Item {
        var key: Int64
        var prepared: String
        var shield: NameShield.Shielded?
    }

    /// يترجم دفعة ويحفظها. false إذا ولا جملة نجحت (ما منحفظ شي حتى ما نخرّب الطابور).
    private func translate(_ batch: [(key: Int64, en: String)], session: TranslationSession) async -> Bool {
        let s = AppSettings.shared.current
        let latin = s.namesLatin
        let protect = s.protectNames
        let names: [NameEntry] = await MainActor.run { protect ? NameGlossary.shared.active : [] }

        var results: [(key: Int64, ar: String)] = []
        var items: [Item] = []
        for b in batch {
            let prepared = StreamEngine.prepared(b.en)
            if let d = UIPhrases.lookup(prepared) {
                results.append((key: b.key, ar: d))
                continue
            }
            items.append(Item(key: b.key, prepared: prepared, shield: NameShield.shield(prepared, names: names)))
        }

        var succeeded = results.count
        if !items.isEmpty {
            let requests = items.enumerated().map { i, it in
                TranslationSession.Request(sourceText: it.shield?.text ?? it.prepared, clientIdentifier: String(i))
            }
            var got: [String: String] = [:]
            if let responses = try? await session.translations(from: requests) {
                for r in responses {
                    if let id = r.clientIdentifier { got[id] = r.targetText }
                }
            }
            var plainAgain: [Item] = []
            for (i, it) in items.enumerated() {
                var target = got[String(i)]
                if target == nil {
                    target = try? await session.translate(it.shield?.text ?? it.prepared).targetText
                }
                guard let t = target else {
                    results.append((key: it.key, ar: ""))
                    continue
                }
                if let sh = it.shield {
                    if let f = NameShield.restore(t, sh, latin: latin) {
                        results.append((key: it.key, ar: f))
                        succeeded += 1
                    } else {
                        plainAgain.append(it)
                    }
                } else {
                    results.append((key: it.key, ar: NameShield.patchLatin(t, names: names, toArabic: !latin)))
                    succeeded += 1
                }
            }
            for it in plainAgain {
                if let plain = try? await session.translate(it.prepared).targetText {
                    results.append((key: it.key, ar: NameShield.patchLatin(plain, names: names, toArabic: !latin)))
                    succeeded += 1
                } else {
                    results.append((key: it.key, ar: ""))
                }
            }
        }

        guard succeeded > 0 else { return false }
        GameText.shared.save(results)
        recordSpeed(succeeded)
        return true
    }
}
