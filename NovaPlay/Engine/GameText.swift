import Foundation
import SQLite3

// ───────────────────────────────────────────────────────────────
//  نص اللعبة المستورد (ملف TSV من اللعبة نفسها).
//  الملف بيتحوّل لفهرس SQLite محلي على الجهاز (ما بيطلع من الجهاز ولا بينرفع لأي مكان).
//  كل جملة إنجليزية فريدة إلها ترجمة عربية جاهزة (بتنعبّى بالخلفية عبر GameTextTranslator)،
//  فلما الشاشة تقرا جملة موجودة بالفهرس، الترجمة بتطلع فورًا بدون ما نستنى آبل.
// ───────────────────────────────────────────────────────────────

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func sqlExec(_ db: OpaquePointer?, _ sql: String) -> Bool {
    sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
}

private func sqlPrepare(_ db: OpaquePointer?, _ sql: String) -> OpaquePointer? {
    var st: OpaquePointer?
    if sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK { return st }
    sqlite3_finalize(st)
    return nil
}

private func columnText(_ st: OpaquePointer?, _ i: Int32) -> String? {
    guard let c = sqlite3_column_text(st, i) else { return nil }
    return String(cString: c)
}

private func bindText(_ st: OpaquePointer?, _ i: Int32, _ s: String) {
    sqlite3_bind_text(st, i, s, -1, sqliteTransient)
}

// MARK: - تطبيع النص وتنظيف وسوم اللعبة

enum GameTextNorm {
    /// نفس القاعدة بالاستيراد وبالبحث: حروف صغيرة، الفاصلة العليا بس، وكل شي تاني مسافة.
    static func normalize(_ b: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(b.count)
        var sep = true
        var i = 0
        let n = b.count
        while i < n {
            let c = b[i]
            if c < 0x80 {
                if c >= 0x41 && c <= 0x5A {
                    out.append(c + 32); sep = false
                } else if (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x27 {
                    out.append(c); sep = false
                } else if !sep {
                    out.append(0x20); sep = true
                }
                i += 1
                continue
            }
            let len = c < 0xE0 ? 2 : (c < 0xF0 ? 3 : 4)
            if c < 0xC0 || i + len > n {
                if !sep { out.append(0x20); sep = true }
                i += 1
                continue
            }
            if c == 0xC2 || c >= 0xF0 {
                if !sep { out.append(0x20); sep = true }
            } else if c == 0xE2 {
                if b[i + 1] == 0x80 && (b[i + 2] == 0x98 || b[i + 2] == 0x99) {
                    out.append(0x27); sep = false          // ‘ ’ ← '
                } else if !sep {
                    out.append(0x20); sep = true
                }
            } else if c == 0xC3 {
                let d = b[i + 1]
                if d == 0x97 || d == 0xB7 {
                    if !sep { out.append(0x20); sep = true }
                } else {
                    out.append(c)
                    out.append((d >= 0x80 && d <= 0x9E) ? d &+ 0x20 : d)
                    sep = false
                }
            } else {
                for k in 0..<len { out.append(b[i + k]) }
                sep = false
            }
            i += len
        }
        while let last = out.last, last == 0x20 { out.removeLast() }
        return out
    }

    static func normalize(_ s: String) -> [UInt8] {
        Array(s.utf8).withUnsafeBufferPointer { normalize($0) }
    }

    /// FNV-1a 64 بت، مخزّن كـ Int64 (نفس الأرقام بالاستيراد وبالبحث).
    static func fnv(_ b: [UInt8]) -> Int64 {
        var h: UInt64 = 0xcbf29ce484222325
        for c in b {
            h ^= UInt64(c)
            h = h &* 0x100000001b3
        }
        return Int64(bitPattern: h)
    }

    static func key(_ s: String) -> Int64 { fnv(normalize(s)) }

    static func hasLetter(_ n: [UInt8]) -> Bool {
        n.contains { ($0 >= 0x61 && $0 <= 0x7A) || $0 >= 0x80 }
    }

    /// تشابه Dice على أزواج الحروف (0…1): بيصحّح أخطاء قراءة الشاشة.
    static func dice(_ a: [UInt8], _ b: [UInt8]) -> Double {
        func grams(_ s: [UInt8]) -> [UInt16: Int] {
            let t = s.filter { $0 != 0x20 }
            var m: [UInt16: Int] = [:]
            if t.count >= 2 {
                for i in 0..<(t.count - 1) {
                    let g = (UInt16(t[i]) << 8) | UInt16(t[i + 1])
                    m[g, default: 0] += 1
                }
            }
            return m
        }
        let x = grams(a), y = grams(b)
        var inter = 0
        for (k, v) in x {
            if let w = y[k] { inter += min(v, w) }
        }
        let total = x.values.reduce(0, +) + y.values.reduce(0, +)
        return total == 0 ? 0 : Double(2 * inter) / Double(total)
    }

    /// يحوّل نص صف من الملف لمقاطع إنجليزية نظيفة (كل بطاقة ترجمة مقطع).
    /// nil = الصف فيه علامات بتنملى وقت اللعب (~1~ مثلًا): منتجاهله.
    static func clean(_ p: UnsafeBufferPointer<UInt8>, unquote: Bool) -> [[UInt8]]? {
        var segs: [[UInt8]] = []
        var cur: [UInt8] = []
        cur.reserveCapacity(p.count)
        let n = p.count
        var i = 0
        while i < n {
            let c = p[i]
            if c == 0x22, unquote, i + 1 < n, p[i + 1] == 0x22 {          // "" ← "
                cur.append(0x22); i += 2; continue
            }
            if c == 0x5C, i + 1 < n {                                      // \n \t \r \\
                let d = p[i + 1]
                if d == 0x6E || d == 0x74 || d == 0x72 { cur.append(0x20); i += 2; continue }
                if d == 0x5C { cur.append(0x5C); i += 2; continue }
            }
            if c == 0x7E {                                                 // ~tag~
                var j = i + 1
                let limit = min(n, i + 42)
                while j < limit, p[j] != 0x7E, p[j] > 0x20 { j += 1 }
                if j < n, j > i + 1, p[j] == 0x7E {
                    let first = p[i + 1]
                    if first >= 0x30 && first <= 0x39 { return nil }       // ~1~ ~2~ …
                    if j - i - 1 >= 3, first == 0x73, p[i + 2] == 0x6C, p[i + 3] == 0x3A {   // ~sl:…~
                        segs.append(cur)
                        cur.removeAll(keepingCapacity: true)
                    } else {
                        cur.append(0x20)
                    }
                    i = j + 1
                    continue
                }
            }
            cur.append(c)
            i += 1
        }
        segs.append(cur)

        var out: [[UInt8]] = []
        for s in segs {
            var t: [UInt8] = []
            t.reserveCapacity(s.count)
            var pendingSpace = false
            for b in s {
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                    pendingSpace = !t.isEmpty
                    continue
                }
                if pendingSpace { t.append(0x20); pendingSpace = false }
                t.append(b)
            }
            if !t.isEmpty { out.append(t) }
        }
        return out
    }
}

// MARK: - قارئ مستقل (اتصال للقراءة فقط، على خيطه)

private final class GameTextReader {
    struct Hit {
        var key: Int64
        var en: String
        var ar: String?
    }

    let queue: DispatchQueue
    private var db: OpaquePointer?
    private var stRow: OpaquePointer?
    private var stFuzzy: OpaquePointer?
    private var df: [String: Int32] = [:]
    private var ftsOK = false
    private var opened = false

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    // داخل queue
    private func openIfNeeded() -> Bool {
        if opened { return db != nil }
        opened = true
        var h: OpaquePointer?
        guard sqlite3_open_v2(GameText.dbURL.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(h)
            return false
        }
        db = h
        sqlite3_busy_timeout(h, 3000)
        stRow = sqlPrepare(h, "SELECT ar FROM txt WHERE key=?1")
        if let probe = sqlPrepare(h, "SELECT 1 FROM sqlite_master WHERE name='txtfts'") {
            ftsOK = sqlite3_step(probe) == SQLITE_ROW
            sqlite3_finalize(probe)
        }
        if ftsOK {
            stFuzzy = sqlPrepare(h, "SELECT t.key, t.en, t.ar FROM txtfts f JOIN txt t ON t.key=f.rowid WHERE txtfts MATCH ?1 ORDER BY rank LIMIT 20")
            if let v = sqlPrepare(h, "SELECT term, doc FROM txtvocab") {
                while sqlite3_step(v) == SQLITE_ROW {
                    if let t = columnText(v, 0) { df[t] = sqlite3_column_int(v, 1) }
                }
                sqlite3_finalize(v)
            }
            if stFuzzy == nil || df.isEmpty { ftsOK = false }
        }
        return true
    }

    func close() {
        queue.sync {
            sqlite3_finalize(stRow); stRow = nil
            sqlite3_finalize(stFuzzy); stFuzzy = nil
            if let d = db { sqlite3_close(d) }
            db = nil
            opened = false
            df = [:]
            ftsOK = false
        }
    }

    /// هل المفتاح موجود بالفهرس؟ ومعه الترجمة إن جهزت.
    func row(_ key: Int64) -> (exists: Bool, ar: String?) {
        queue.sync { () -> (exists: Bool, ar: String?) in
            guard openIfNeeded(), let st = stRow else { return (false, nil) }
            sqlite3_reset(st)
            sqlite3_bind_int64(st, 1, key)
            defer { sqlite3_reset(st) }
            guard sqlite3_step(st) == SQLITE_ROW else { return (false, nil) }
            let ar = columnText(st, 0)
            return (true, (ar?.isEmpty == false) ? ar : nil)
        }
    }

    /// بحث تقريبي: كلمات الجملة النادرة أولًا، وبعدين نقيس التشابه.
    func fuzzy(_ nb: [UInt8]) -> Hit? {
        queue.sync { () -> Hit? in
            guard openIfNeeded(), ftsOK, let st = stFuzzy else { return nil }
            let norm = String(decoding: nb, as: UTF8.self)
            let toks = norm.split(whereSeparator: { $0 == " " || $0 == "'" })
                .map { String($0) }
                .filter { $0.utf8.count >= 3 }
            var seen = Set<String>()
            var uniq: [String] = []
            for t in toks where df[t] != nil {
                if seen.insert(t).inserted { uniq.append(t) }
            }
            uniq.sort { (df[$0] ?? 0) < (df[$1] ?? 0) }
            guard !uniq.isEmpty else { return nil }
            var lastCount = 0
            for take in [3, 8] {
                let stage = Array(uniq.prefix(take))
                if stage.count == lastCount { continue }
                lastCount = stage.count
                if let h = best(tokens: stage, nb: nb, st: st) { return h }
            }
            return nil
        }
    }

    private func best(tokens: [String], nb: [UInt8], st: OpaquePointer) -> Hit? {
        let query = tokens.map { "\"\($0)\"" }.joined(separator: " OR ")
        sqlite3_reset(st)
        bindText(st, 1, query)
        defer { sqlite3_reset(st) }
        var top: (score: Double, hit: Hit)?
        while sqlite3_step(st) == SQLITE_ROW {
            let key = sqlite3_column_int64(st, 0)
            guard let en = columnText(st, 1) else { continue }
            let ar = columnText(st, 2)
            let d = GameTextNorm.dice(nb, GameTextNorm.normalize(en))
            if top == nil || d > top!.score {
                top = (d, Hit(key: key, en: en, ar: (ar?.isEmpty == false) ? ar : nil))
            }
        }
        if let t = top, t.score >= 0.85 { return t.hit }
        return nil
    }
}

// MARK: - المخزن

final class GameText: ObservableObject {
    static let shared = GameText()

    struct Stats: Equatable {
        var unique = 0          // جمل إنجليزية فريدة
        var translated = 0      // جاهزة بالعربي
        var pending = 0         // لسا ما ترجمت
        var tables = 0
        var imported = false
        var fileName = ""
        var sizeMB = 0
    }

    enum Match {
        case arabic(String)         // ترجمة جاهزة
        case corrected(String)      // النص الإنجليزي الصحيح (قراءة الشاشة كانت غلط)، لسا بدون ترجمة
    }

    @Published private(set) var stats = Stats()
    @Published private(set) var progress: Double?
    @Published private(set) var phase = ""

    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GameText", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static var dbURL: URL { dir.appendingPathComponent("gametext.sqlite") }

    var hasDB: Bool { FileManager.default.fileExists(atPath: Self.dbURL.path) }

    /// كاتب وحيد (استيراد، ترجمة مسبقة، أولويات). القراءة من اتصالين تانيين حتى ما نعطّل قراءة الشاشة.
    private let q = DispatchQueue(label: "nova.gametext.writer", qos: .utility)
    private var db: OpaquePointer?
    private let readerExact = GameTextReader(label: "nova.gametext.exact")
    private let readerFuzzy = GameTextReader(label: "nova.gametext.fuzzy")
    private let flag = NSLock()
    private var _ready = false
    private var _busy = false
    private var lastPrefetch: Int64 = 0      // على q بس

    private init() {
        if hasDB {
            q.async { [weak self] in self?.openExisting() }
        }
    }

    // MARK: حالة

    var canLookup: Bool {
        flag.lock(); defer { flag.unlock() }
        return _ready && !_busy
    }

    var isBusy: Bool {
        flag.lock(); defer { flag.unlock() }
        return _busy
    }

    private func setReady(_ v: Bool) {
        flag.lock(); _ready = v; flag.unlock()
    }

    private func setBusy(_ v: Bool) {
        flag.lock(); _busy = v; flag.unlock()
    }

    private func publish(phase: String? = nil, progress: Double?? = nil) {
        DispatchQueue.main.async {
            if let phase { self.phase = phase }
            if let progress { self.progress = progress }
        }
    }

    // MARK: فتح قاعدة موجودة

    private func openWriter() -> Bool {
        if db != nil { return true }
        var h: OpaquePointer?
        guard sqlite3_open_v2(Self.dbURL.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(h)
            return false
        }
        db = h
        sqlite3_busy_timeout(h, 5000)
        _ = sqlExec(h, "PRAGMA journal_mode=WAL")
        _ = sqlExec(h, "PRAGMA synchronous=NORMAL")
        _ = sqlExec(h, "CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)")
        var u = Self.dir
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
        return true
    }

    private func openExisting() {
        guard openWriter(), metaGet("imported") == "1" else { return }
        syncModeLocked()
        refreshStatsLocked()
        setReady(true)
    }

    private func metaGet(_ k: String) -> String? {
        guard let st = sqlPrepare(db, "SELECT v FROM meta WHERE k=?1") else { return nil }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, k)
        return sqlite3_step(st) == SQLITE_ROW ? columnText(st, 0) : nil
    }

    private func metaSet(_ k: String, _ v: String) {
        guard let st = sqlPrepare(db, "INSERT OR REPLACE INTO meta(k,v) VALUES(?1,?2)") else { return }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, k)
        bindText(st, 2, v)
        sqlite3_step(st)
    }

    private func scalar(_ sql: String) -> Int {
        guard let st = sqlPrepare(db, sql) else { return 0 }
        defer { sqlite3_finalize(st) }
        return sqlite3_step(st) == SQLITE_ROW ? Int(sqlite3_column_int64(st, 0)) : 0
    }

    /// ترجمات الأسماء بالإنجليزي وبالعربي مو نفس الشي: إذا تغيّر الوضع منعيد الترجمة.
    private func syncModeLocked() {
        let latin = AppSettings.shared.current.namesLatin ? "1" : "0"
        if metaGet("latin") != latin {
            _ = sqlExec(db, "UPDATE txt SET ar=NULL")
            metaSet("latin", latin)
        }
    }

    func syncMode() {
        q.async { [weak self] in
            guard let self, self.db != nil, !self.isBusy else { return }
            let before = self.metaGet("latin")
            self.syncModeLocked()
            if before != self.metaGet("latin") { self.refreshStatsLocked() }
        }
    }

    private func refreshStatsLocked() {
        var s = Stats()
        s.imported = metaGet("imported") == "1"
        s.fileName = metaGet("file") ?? ""
        s.tables = Int(metaGet("tables") ?? "0") ?? 0
        s.unique = scalar("SELECT COUNT(*) FROM txt")
        s.translated = scalar("SELECT COUNT(*) FROM txt WHERE ar IS NOT NULL AND ar<>''")
        s.pending = scalar("SELECT COUNT(*) FROM txt WHERE ar IS NULL AND pri<9")
        if let a = try? FileManager.default.attributesOfItem(atPath: Self.dbURL.path), let n = a[.size] as? Int64 {
            s.sizeMB = Int(n / 1_048_576)
        }
        DispatchQueue.main.async { self.stats = s }
    }

    // MARK: بحث وقت اللعب

    /// مطابقة دقيقة (سريعة جدًا، آمنة من أي خيط). nil إذا الجملة مو بالفهرس أو لسا ما ترجمت.
    func exact(_ text: String) -> String? {
        guard canLookup, text.utf8.count >= 2 else { return nil }
        let k = GameTextNorm.key(text)
        let r = readerExact.row(k)
        guard r.exists else { return nil }
        notePrefetch(key: k)
        return r.ar
    }

    func knows(_ text: String) -> Bool {
        AppSettings.shared.current.gameTextOn && exact(text) != nil
    }

    /// مطابقة تقريبية لما قراءة الشاشة تغلط بحرف أو اثنين.
    func find(_ text: String) -> Match? {
        guard canLookup else { return nil }
        let nb = GameTextNorm.normalize(text)
        guard nb.count >= 6 else { return nil }
        guard let hit = readerFuzzy.fuzzy(nb) else { return nil }
        notePrefetch(key: hit.key)
        if let ar = hit.ar { return .arabic(ar) }
        return .corrected(hit.en)
    }

    /// ترجمة طلعت وقت اللعب (من آبل): منحفظها بالفهرس إذا الجملة منه.
    func remember(english: String, arabic: String) {
        guard canLookup, !arabic.isEmpty else { return }
        let k = GameTextNorm.key(english)
        q.async { [weak self] in
            guard let self, self.db != nil,
                  let st = sqlPrepare(self.db, "UPDATE txt SET ar=?1 WHERE key=?2 AND (ar IS NULL OR ar='')") else { return }
            bindText(st, 1, arabic)
            sqlite3_bind_int64(st, 2, k)
            sqlite3_step(st)
            sqlite3_finalize(st)
            if sqlite3_changes(self.db) > 0 {
                DispatchQueue.main.async {
                    self.stats.translated += 1
                    self.stats.pending = max(0, self.stats.pending - 1)
                }
            }
        }
    }

    /// لما نلاقي سطر باللعبة، منرفع أولوية الأسطر القريبة منه (±) حتى تنترجم قبل ما توصلها.
    private func notePrefetch(key: Int64) {
        q.async { [weak self] in
            guard let self, self.db != nil, !self.isBusy, key != self.lastPrefetch else { return }
            self.lastPrefetch = key
            guard let st = sqlPrepare(self.db, "SELECT tbl, id FROM line WHERE key=?1 LIMIT 4") else { return }
            sqlite3_bind_int64(st, 1, key)
            var locs: [(Int64, Int64)] = []
            while sqlite3_step(st) == SQLITE_ROW {
                locs.append((sqlite3_column_int64(st, 0), sqlite3_column_int64(st, 1)))
            }
            sqlite3_finalize(st)
            // جملة عامة (Yes, Okay…) بمواقع كتير: ما منعرف وين نحنا
            guard !locs.isEmpty, locs.count <= 3 else { return }
            let sql = "UPDATE txt SET pri=0 WHERE ar IS NULL AND pri>0 AND pri<9 AND key IN (SELECT key FROM line WHERE tbl=?1 AND id BETWEEN ?2 AND ?3)"
            guard let up = sqlPrepare(self.db, sql) else { return }
            for (tb, id) in locs {
                sqlite3_reset(up)
                sqlite3_bind_int64(up, 1, tb)
                sqlite3_bind_int64(up, 2, id - 20 * 16)
                sqlite3_bind_int64(up, 3, id + 140 * 16)
                sqlite3_step(up)
            }
            sqlite3_finalize(up)
        }
    }

    // MARK: الترجمة المسبقة (يستعملها GameTextTranslator)

    func nextBatch(limit: Int, prefetchOnly: Bool) -> [(key: Int64, en: String)] {
        q.sync { () -> [(key: Int64, en: String)] in
            guard db != nil, !isBusy else { return [] }
            guard let st = sqlPrepare(db, "SELECT key, en FROM txt WHERE ar IS NULL AND pri<=?1 ORDER BY pri, seq LIMIT ?2") else { return [] }
            defer { sqlite3_finalize(st) }
            sqlite3_bind_int(st, 1, prefetchOnly ? 0 : 3)
            sqlite3_bind_int(st, 2, Int32(limit))
            var out: [(key: Int64, en: String)] = []
            while sqlite3_step(st) == SQLITE_ROW {
                if let en = columnText(st, 1) { out.append((key: sqlite3_column_int64(st, 0), en: en)) }
            }
            return out
        }
    }

    /// ar فاضي = فشلت ترجمتها (بتطلع من الطابور).
    func save(_ results: [(key: Int64, ar: String)]) {
        guard !results.isEmpty else { return }
        q.sync {
            guard db != nil else { return }
            _ = sqlExec(db, "BEGIN")
            if let st = sqlPrepare(db, "UPDATE txt SET ar=?1 WHERE key=?2") {
                for r in results {
                    sqlite3_reset(st)
                    bindText(st, 1, r.ar)
                    sqlite3_bind_int64(st, 2, r.key)
                    sqlite3_step(st)
                }
                sqlite3_finalize(st)
            }
            _ = sqlExec(db, "COMMIT")
        }
        let good = results.filter { !$0.ar.isEmpty }.count
        DispatchQueue.main.async {
            self.stats.translated += good
            self.stats.pending = max(0, self.stats.pending - results.count)
        }
    }

    // MARK: الاستيراد

    private final class ImportState {
        var pos = 0
        var row = 0
        var colText = 0, colGroup = 0, colTable = 0, colCat = 0, maxCol = 0
        var tables: [UInt64: Int] = [:]
        var skipped = 0
        var segments = 0
        var insTxt: OpaquePointer?
        var insLine: OpaquePointer?
    }

    private func onQ<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            q.async { c.resume(returning: work()) }
        }
    }

    /// يرجع نص الخطأ، أو nil إذا نجح.
    func importFile(_ url: URL) async -> String? {
        guard !isBusy else { return "في عملية شغّالة هلق، استنى تخلص" }
        setBusy(true)
        setReady(false)
        publish(phase: "جارٍ قراءة الملف…", progress: .some(0))
        readerExact.close()
        readerFuzzy.close()

        let scoped = url.startAccessingSecurityScopedResource()
        let tmp = await Self.copyToTemp(url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let tmp else {
            await restoreAfterFailure()
            return "ما قدرت أقرا الملف. جرّب تنزّله على الجهاز أول (مو بس على iCloud)"
        }
        defer { try? FileManager.default.removeItem(at: tmp) }

        guard let data = try? Data(contentsOf: tmp, options: .alwaysMapped), data.count > 2000 else {
            await restoreAfterFailure()
            return "الملف فاضي أو ما انقرا"
        }

        let state = ImportState()
        let prepared = await onQ { self.prepareImport(state, data) }
        guard prepared else {
            await onQ { self.abortImport(state) }
            await restoreAfterFailure()
            return "الملف مو بالشكل المتوقع. لازم يكون en-US.tsv (أعمدة group وtable وcategory وtext)"
        }

        publish(phase: "جارٍ بناء الفهرس…")
        var finished = false
        while !finished {
            finished = await onQ { self.importChunk(data, state, rows: 20_000) }
            publish(progress: .some(min(0.9, Double(state.pos) / Double(max(1, data.count)) * 0.9)))
        }

        publish(phase: "جارٍ تثبيت الجداول…", progress: .some(0.92))
        let committed = await onQ { self.commitImport(state, fileName: url.lastPathComponent) }
        guard committed, state.segments > 1000 else {
            await restoreAfterFailure()
            return "ما لقيت نص كافي بالملف (\(state.segments) سطر)"
        }

        publish(phase: "جارٍ بناء البحث التقريبي…", progress: .some(0.95))
        await onQ { self.buildSearch() }

        publish(phase: "", progress: .some(1))
        await onQ { self.refreshStatsLocked() }
        setReady(true)
        setBusy(false)
        publish(progress: .some(nil))
        return nil
    }

    private func restoreAfterFailure() async {
        let ok = await onQ { () -> Bool in
            guard self.db != nil || self.hasDB, self.openWriter() else { return false }
            return self.metaGet("imported") == "1"
        }
        setReady(ok)
        setBusy(false)
        publish(phase: "", progress: .some(nil))
        if ok { await onQ { self.refreshStatsLocked() } }
    }

    private static func copyToTemp(_ url: URL) async -> URL? {
        await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("gametext-import.tsv")
                try? FileManager.default.removeItem(at: dest)
                var coordError: NSError?
                var ok = false
                NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
                    do {
                        try FileManager.default.copyItem(at: readURL, to: dest)
                        ok = true
                    } catch {
                        ok = false
                    }
                }
                c.resume(returning: ok ? dest : nil)
            }
        }
    }

    private func parseHeader(_ data: Data, _ st: ImportState) -> Bool {
        guard let nl = data.firstIndex(of: 0x0A), nl < 4096 else { return false }
        let header = String(decoding: data[0..<nl], as: UTF8.self)
        let cols = header.split(separator: "\t", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"\r\u{FEFF} ")).lowercased() }
        guard let t = cols.firstIndex(of: "text"),
              let g = cols.firstIndex(of: "group"),
              let tb = cols.firstIndex(of: "table"),
              let c = cols.firstIndex(of: "category"),
              max(t, g, tb, c) < 16 else { return false }
        st.colText = t
        st.colGroup = g
        st.colTable = tb
        st.colCat = c
        st.maxCol = max(t, g, tb, c)
        st.pos = nl + 1
        return true
    }

    private func prepareImport(_ st: ImportState, _ data: Data) -> Bool {
        guard openWriter(), parseHeader(data, st) else { return false }
        // نحفظ الترجمات القديمة (إذا في) لنرجّعها بعد الاستيراد الجديد
        _ = sqlExec(db, "DROP TABLE IF EXISTS temp.old_ar")
        _ = sqlExec(db, "CREATE TEMP TABLE old_ar AS SELECT key, ar FROM txt WHERE ar IS NOT NULL AND ar<>''")
        for t in ["txtvocab", "txtfts", "txt", "line"] { _ = sqlExec(db, "DROP TABLE IF EXISTS \(t)") }
        _ = sqlExec(db, "DELETE FROM meta WHERE k='imported'")
        guard sqlExec(db, "CREATE TABLE txt(key INTEGER PRIMARY KEY, en TEXT NOT NULL, ar TEXT, pri INTEGER NOT NULL, seq INTEGER NOT NULL)"),
              sqlExec(db, "CREATE TABLE line(tbl INTEGER NOT NULL, id INTEGER NOT NULL, key INTEGER NOT NULL, PRIMARY KEY(tbl, id)) WITHOUT ROWID"),
              sqlExec(db, "BEGIN") else { return false }
        st.insTxt = sqlPrepare(db, "INSERT INTO txt(key,en,ar,pri,seq) VALUES(?1,?2,NULL,?3,?4) ON CONFLICT(key) DO UPDATE SET pri=MIN(pri,excluded.pri)")
        st.insLine = sqlPrepare(db, "INSERT OR IGNORE INTO line(tbl,id,key) VALUES(?1,?2,?3)")
        return st.insTxt != nil && st.insLine != nil
    }

    private func abortImport(_ st: ImportState) {
        sqlite3_finalize(st.insTxt); st.insTxt = nil
        sqlite3_finalize(st.insLine); st.insLine = nil
        _ = sqlExec(db, "ROLLBACK")
    }

    private func categoryPriority(_ p: UnsafeBufferPointer<UInt8>, _ a: Int, _ b: Int) -> Int32 {
        let len = b - a
        guard len > 0 else { return 2 }
        switch (len, p[a]) {
        case (2, 0x75): return 1        // ui
        case (6, 0x73): return 3        // social
        case (12, 0x73): return 9       // speaker_name: ما بتنترجم
        default: return 2               // dialogue
        }
    }

    /// يعالج حتى `rows` صف. يرجع true لما يخلص الملف.
    private func importChunk(_ data: Data, _ st: ImportState, rows limit: Int) -> Bool {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var starts = [Int](repeating: 0, count: 18)
            var ends = [Int](repeating: 0, count: 18)
            var done = 0
            while st.pos < n && done < limit {
                let lineStart = st.pos
                var e = lineStart
                while e < n && p[e] != 0x0A { e += 1 }
                st.pos = e + 1
                done += 1
                let rn = st.row
                st.row += 1
                if e > lineStart && p[e - 1] == 0x0D { e -= 1 }
                if e <= lineStart { continue }

                var f = 0
                starts[0] = lineStart
                var i = lineStart
                while i < e && f < 16 {
                    if p[i] == 0x09 {
                        ends[f] = i
                        f += 1
                        starts[f] = i + 1
                    }
                    i += 1
                }
                ends[f] = e
                guard f + 1 > st.maxCol else { st.skipped += 1; continue }

                // معرّف الجدول (group + table)
                var h: UInt64 = 0xcbf29ce484222325
                var k = starts[st.colGroup]
                while k < ends[st.colGroup] { h ^= UInt64(p[k]); h = h &* 0x100000001b3; k += 1 }
                h = h &+ 0x9E3779B97F4A7C15
                k = starts[st.colTable]
                while k < ends[st.colTable] { h ^= UInt64(p[k]); h = h &* 0x100000001b3; k += 1 }
                let tb: Int
                if let known = st.tables[h] { tb = known } else { tb = st.tables.count; st.tables[h] = tb }

                var a = starts[st.colText]
                var b = ends[st.colText]
                var quoted = false
                if b - a >= 2 && p[a] == 0x22 && p[b - 1] == 0x22 { a += 1; b -= 1; quoted = true }
                guard b > a else { continue }
                guard let segs = GameTextNorm.clean(UnsafeBufferPointer(rebasing: p[a..<b]), unquote: quoted) else {
                    st.skipped += 1
                    continue
                }
                let pri = categoryPriority(p, starts[st.colCat], ends[st.colCat])

                for (si, s) in segs.enumerated() {
                    let nb = s.withUnsafeBufferPointer { GameTextNorm.normalize($0) }
                    guard GameTextNorm.hasLetter(nb) else { continue }
                    let key = GameTextNorm.fnv(nb)

                    sqlite3_reset(st.insTxt)
                    sqlite3_bind_int64(st.insTxt, 1, key)
                    s.withUnsafeBufferPointer { (bp: UnsafeBufferPointer<UInt8>) -> Void in
                        guard let base = bp.baseAddress else { return }
                        base.withMemoryRebound(to: CChar.self, capacity: bp.count) { (cp: UnsafePointer<CChar>) -> Void in
                            _ = sqlite3_bind_text(st.insTxt, 2, cp, Int32(bp.count), sqliteTransient)
                        }
                    }
                    sqlite3_bind_int(st.insTxt, 3, pri)
                    sqlite3_bind_int64(st.insTxt, 4, Int64(rn))
                    sqlite3_step(st.insTxt)

                    sqlite3_reset(st.insLine)
                    sqlite3_bind_int64(st.insLine, 1, Int64(tb))
                    sqlite3_bind_int64(st.insLine, 2, Int64(rn * 16 + min(si, 15)))
                    sqlite3_bind_int64(st.insLine, 3, key)
                    sqlite3_step(st.insLine)
                    st.segments += 1
                }
            }
            return st.pos >= n
        }
    }

    private func commitImport(_ st: ImportState, fileName: String) -> Bool {
        sqlite3_finalize(st.insTxt); st.insTxt = nil
        sqlite3_finalize(st.insLine); st.insLine = nil
        guard sqlExec(db, "COMMIT") else {
            _ = sqlExec(db, "ROLLBACK")
            return false
        }
        _ = sqlExec(db, "CREATE INDEX line_key ON line(key)")
        _ = sqlExec(db, "CREATE INDEX txt_todo ON txt(pri, seq) WHERE ar IS NULL")
        // نرجّع الترجمات القديمة
        _ = sqlExec(db, "UPDATE txt SET ar=(SELECT ar FROM temp.old_ar o WHERE o.key=txt.key) WHERE key IN (SELECT key FROM temp.old_ar)")
        _ = sqlExec(db, "DROP TABLE IF EXISTS temp.old_ar")
        metaSet("file", fileName)
        metaSet("tables", String(st.tables.count))
        metaSet("latin", AppSettings.shared.current.namesLatin ? "1" : "0")
        metaSet("imported", "1")
        return true
    }

    private func buildSearch() {
        let ok = sqlExec(db, "CREATE VIRTUAL TABLE txtfts USING fts5(en, content='txt', content_rowid='key')")
            && sqlExec(db, "INSERT INTO txtfts(txtfts) VALUES('rebuild')")
            && sqlExec(db, "CREATE VIRTUAL TABLE txtvocab USING fts5vocab(txtfts, 'row')")
        if !ok {
            // ما في FTS5 أو فشل البناء: منكمل بالمطابقة الدقيقة بس
            _ = sqlExec(db, "DROP TABLE IF EXISTS txtvocab")
            _ = sqlExec(db, "DROP TABLE IF EXISTS txtfts")
        }
        metaSet("fts", ok ? "1" : "0")
    }

    // MARK: مسح

    func wipe() async {
        setBusy(true)
        setReady(false)
        readerExact.close()
        readerFuzzy.close()
        await onQ {
            if let d = self.db { sqlite3_close(d) }
            self.db = nil
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: Self.dbURL.path + suffix)
            }
        }
        DispatchQueue.main.async { self.stats = Stats() }
        setBusy(false)
    }
}
