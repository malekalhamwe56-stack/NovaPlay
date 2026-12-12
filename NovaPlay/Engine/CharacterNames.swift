import Foundation
import NaturalLanguage
import SwiftUI

// ───────────────────────────────────────────────────────────────
//  أسماء الشخصيات: تُكتشف من الحوارات، تُحفظ لكل لعبة، ولا تُترجم حرفيًا.
//  «Joy» تبقى «جوي» مش «فرح»، و«KRATOS:» تصير «كراتوس:» قبل الجملة.
// ───────────────────────────────────────────────────────────────

struct NameEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var original: String          // كما يظهر في اللعبة
    var arabic: String            // كما يُعرض في الترجمة
    var female = false            // يساعد الترجمة على تذكير/تأنيث الفعل
    var enabled = true            // لا = مش اسم، ترجم الكلمة عادي
    var auto = false              // اكتُشف تلقائيًا
    var seen = 1
    var color: Int?               // لون الاسم بالترجمة (رقم من NameColors)، nil = تلقائي

    var colorIndex: Int { color ?? NameColors.auto(for: original) }
}

/// ألوان أسماء الشخصيات: كل شخصية لونها ثابت بكل الجلسات.
enum NameColors {
    static let palette: [Color] = [
        Color(hex: 0x5AC8FA), Color(hex: 0xFFD60A), Color(hex: 0xFF6482), Color(hex: 0x30D158),
        Color(hex: 0xBF5AF2), Color(hex: 0xFF9F0A), Color(hex: 0x64D2FF), Color(hex: 0xA2E635),
    ]

    static func color(_ i: Int) -> Color { palette[((i % palette.count) + palette.count) % palette.count] }

    /// رقم ثابت من الاسم (hashValue يتغير مع كل تشغيل فما بينفع).
    static func auto(for name: String) -> Int {
        var h: UInt32 = 5381
        for u in name.lowercased().unicodeScalars { h = (h &* 33) &+ u.value }
        return Int(h % UInt32(palette.count))
    }
}

/// قطعة من الترجمة: نص عادي، أو اسم شخصية بلونه.
struct ArabicRun: Equatable {
    var text: String
    var color: Int?

    /// يقسم النص العربي ويلوّن أسماء الشخصيات الموجودة فيه.
    static func colorize(_ text: String, names: [NameEntry], latin: Bool = false) -> [ArabicRun] {
        func key(_ e: NameEntry) -> String { latin ? e.original : e.arabic }
        let usable = names.filter { $0.enabled && key($0).count >= 2 }
            .sorted { key($0).count > key($1).count }
        guard !usable.isEmpty, !text.isEmpty else { return [ArabicRun(text: text, color: nil)] }
        var runs = [ArabicRun(text: text, color: nil)]
        for e in usable {
            var next: [ArabicRun] = []
            for r in runs {
                guard r.color == nil else { next.append(r); continue }
                var rest = Substring(r.text)
                while let range = rest.range(of: key(e), options: latin ? [.caseInsensitive] : []) {
                    // ما نلوّن جزء من كلمة أطول (إلا حروف العطف والجر الملتصقة: وكراتوس، لأتريوس)
                    let before: Character? = range.lowerBound > rest.startIndex ? rest[rest.index(before: range.lowerBound)] : nil
                    let after: Character? = range.upperBound < rest.endIndex ? rest[range.upperBound] : nil
                    let beforeOK = before.map { !$0.isLetter || "وفبكلـ".contains($0) } ?? true
                    let afterOK = after.map { !$0.isLetter } ?? true
                    if beforeOK && afterOK {
                        if range.lowerBound > rest.startIndex { next.append(ArabicRun(text: String(rest[..<range.lowerBound]), color: nil)) }
                        next.append(ArabicRun(text: String(rest[range]), color: e.colorIndex))
                    } else {
                        next.append(ArabicRun(text: String(rest[..<range.upperBound]), color: nil))
                    }
                    rest = rest[range.upperBound...]
                }
                if !rest.isEmpty { next.append(ArabicRun(text: String(rest), color: nil)) }
            }
            runs = next
        }
        return runs
    }

    static func plain(_ runs: [ArabicRun]) -> String { runs.map(\.text).joined() }

    static func attributed(_ runs: [ArabicRun], colored: Bool = true) -> AttributedString {
        var out = AttributedString()
        for r in runs {
            var a = AttributedString(r.text)
            if colored, let c = r.color { a.foregroundColor = NameColors.color(c) }
            out += a
        }
        return out
    }
}

final class NameGlossary: ObservableObject {
    static let shared = NameGlossary()
    static let globalKey = "_all"

    /// المفتاح: رقم اللعبة على الجهاز، أو «_all» للأسماء العامة.
    @Published private(set) var store: [String: [NameEntry]] = [:]
    @Published private(set) var gameID: String?
    @Published private(set) var gameName: String?
    @Published var lastLearned: String?
    /// يتغير مع كل تعديل، حتى تُعاد الترجمات المحفوظة.
    private(set) var version = 0

    private let key = "nova.names.v1"
    private var gameNames: [String: String] = [:]
    private var pending: [String: Int] = [:]     // مرشحون ضعفاء ننتظر تكرارهم

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode(Stored.self, from: data) {
            store = s.store
            gameNames = s.gameNames
        }
    }

    private struct Stored: Codable {
        var store: [String: [NameEntry]]
        var gameNames: [String: String]
    }

    /// مفتاح اللعبة الحالية (أو العام إن لم تُعرف اللعبة).
    var currentKey: String { (gameID?.isEmpty == false) ? gameID! : Self.globalKey }

    func setGame(id: String?, name: String?) {
        let clean = id?.trimmingCharacters(in: .whitespaces)
        if clean != gameID { gameID = clean; version += 1 }
        gameName = name
        if let clean, !clean.isEmpty, let name { gameNames[clean] = name }
    }

    func title(for key: String) -> String {
        key == Self.globalKey ? "كل الألعاب" : (gameNames[key] ?? key)
    }

    /// الأسماء المطبقة الآن: العامة + اللعبة الحالية (اللعبة تغلب عند التكرار).
    var active: [NameEntry] {
        var byName: [String: NameEntry] = [:]
        for e in store[Self.globalKey] ?? [] { byName[e.original.lowercased()] = e }
        if currentKey != Self.globalKey {
            for e in store[currentKey] ?? [] { byName[e.original.lowercased()] = e }
        }
        return Array(byName.values)
    }

    func entries(_ key: String) -> [NameEntry] { store[key] ?? [] }

    var keys: [String] {
        store.keys.sorted { a, b in
            if a == currentKey { return true }
            if b == currentKey { return false }
            return title(for: a) < title(for: b)
        }
    }

    func lookup(_ original: String) -> NameEntry? {
        let k = original.lowercased()
        return active.first { $0.original.lowercased() == k }
    }

    // MARK: - التعديل

    func add(_ original: String, arabic: String? = nil, female: Bool = false, to key: String? = nil) {
        let o = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard o.count >= 2 else { return }
        let k = key ?? currentKey
        var list = store[k] ?? []
        if let i = list.firstIndex(where: { $0.original.lowercased() == o.lowercased() }) {
            list[i].enabled = true
            list[i].auto = false
            if let arabic, !arabic.isEmpty { list[i].arabic = arabic }
            list[i].female = female
        } else {
            let a = (arabic?.isEmpty == false) ? arabic! : Transliterator.arabic(o)
            list.insert(NameEntry(original: o, arabic: a, female: female), at: 0)
        }
        store[k] = list
        changed()
    }

    func update(_ entry: NameEntry, in key: String) {
        guard var list = store[key], let i = list.firstIndex(where: { $0.id == entry.id }) else { return }
        var e = entry
        e.auto = false
        list[i] = e
        store[key] = list
        changed()
    }

    func delete(_ ids: [UUID], in key: String) {
        store[key]?.removeAll { ids.contains($0.id) }
        if store[key]?.isEmpty == true { store[key] = nil }
        changed()
    }

    /// يتعلم من الحوار: المتكلم والأسماء المؤكدة تُضاف فورًا، والضعيفة بعد ما تتكرر مرتين.
    func learn(_ candidates: [NameCandidate]) {
        guard !candidates.isEmpty else { return }
        let k = currentKey
        var list = store[k] ?? []
        let known = Set(active.map { $0.original.lowercased() })
        var added: [String] = []
        for c in candidates {
            let low = c.name.lowercased()
            if let i = list.firstIndex(where: { $0.original.lowercased() == low }) {
                list[i].seen += 1
                continue
            }
            if known.contains(low) { continue }
            if !c.strong {
                pending[low, default: 0] += 1
                if pending[low]! < 2 { continue }
            }
            pending[low] = nil
            list.insert(NameEntry(original: c.name, arabic: Transliterator.arabic(c.name), auto: true), at: 0)
            added.append(c.name)
        }
        store[k] = list
        if !added.isEmpty {
            let shown = added.prefix(2).map { "\($0) ← \(Transliterator.arabic($0))" }.joined(separator: "، ")
            lastLearned = "اسم جديد: \(shown)"
            changed()
        } else {
            save()
        }
    }

    private func changed() {
        version += 1
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Stored(store: store, gameNames: gameNames)) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - الاكتشاف

struct NameCandidate: Equatable {
    var name: String
    var strong: Bool     // متكلم أو اسم شخص مؤكد
}

/// سطر حوار بعد فصل اسم المتكلم: «ATREUS: Father, wait.» ← المتكلم Atreus والجملة «Father, wait.»
struct DialogueSegment: Equatable {
    var speaker: String?
    var text: String
}

enum NameDetector {
    /// كلمات تجي قبل النقطتين وما هي أسماء (تعليمات اللعبة والقوائم).
    private static let notSpeakers: Set<String> = [
        "note", "tip", "tips", "hint", "objective", "objectives", "quest", "mission", "warning", "new", "goal",
        "location", "level", "reward", "rewards", "time", "score", "chapter", "part", "act", "step", "task",
        "press", "hold", "error", "info", "update", "status", "health", "ammo", "item", "items", "skill",
        "difficulty", "mode", "option", "options", "result", "results", "unlocked", "achievement", "trophy",
        "speaker", "subtitle", "subtitles", "controller", "loading", "saving", "save", "load"
    ]

    /// كلمات تبدأ بحرف كبير وسط الجملة وما لازم تعتبر أسماء.
    private static let commonCapitalized: Set<String> = [
        "i", "i'm", "i'll", "i've", "i'd", "ok", "okay", "yes", "no", "hey", "oh", "ah", "well", "look", "come",
        "father", "mother", "dad", "mom", "mum", "brother", "sister", "son", "daughter", "boy", "girl", "sir",
        "lord", "lady", "king", "queen", "prince", "princess", "god", "gods", "goddess", "master", "captain",
        "commander", "doctor", "doc", "mister", "miss", "mr", "mrs", "ms", "uncle", "aunt", "grandpa", "grandma",
        "friend", "kid", "child", "man", "woman", "guys", "everyone", "nobody", "somebody", "please", "thanks",
        "thank", "sorry", "wait", "stop", "go", "run", "help", "now", "here", "there", "what", "why", "how",
        "when", "where", "who", "the", "a", "an", "and", "but", "or", "so", "if", "then", "we", "you", "he",
        "she", "they", "it", "my", "your", "our", "their", "this", "that", "these", "those", "monday",
        "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "english", "arabic", "press", "hold", "start", "options", "select", "menu", "map", "inventory"
    ]

    private static let speakerRegex = try! NSRegularExpression(
        pattern: #"^\s*([A-Za-z][A-Za-z'’\.\-]*(?:\s+[A-Za-z][A-Za-z'’\.\-]*){0,2})\s*[:：]\s*(.+)$"#)

    /// يقسم الأسطر لمقاطع، كل مقطع يبدأ عند سطر فيه «اسم:».
    static func segments(_ lines: [String]) -> [DialogueSegment] {
        var out: [DialogueSegment] = []
        for line in lines {
            if let (speaker, rest) = speaker(in: line) {
                out.append(DialogueSegment(speaker: speaker, text: rest))
            } else if out.isEmpty {
                out.append(DialogueSegment(speaker: nil, text: line))
            } else {
                out[out.count - 1].text += " " + line
            }
        }
        return out
    }

    static func speaker(in line: String) -> (String, String)? {
        let ns = line as NSString
        guard let m = speakerRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let rest = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        let words = name.split(separator: " ")
        guard !rest.isEmpty, name.count >= 2, name.count <= 26,
              !notSpeakers.contains(name.lowercased()),
              words.allSatisfy({ $0.first?.isUppercase == true }) else { return nil }
        return (Transliterator.displayCase(name), rest)
    }

    /// يلقط الأسماء من الحوار: المتكلم، وأسماء الأشخاص والأماكن، والكلمات بحرف كبير وسط الجملة.
    static func candidates(_ segments: [DialogueSegment]) -> [NameCandidate] {
        var out: [NameCandidate] = []
        var seen = Set<String>()
        func add(_ n: String, _ strong: Bool) {
            let clean = n.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
                .replacingOccurrences(of: "’s", with: "").replacingOccurrences(of: "'s", with: "")
            let low = clean.lowercased()
            guard clean.count >= 3, clean.count <= 26, !commonCapitalized.contains(low), !seen.contains(low),
                  clean.first?.isLetter == true else { return }
            seen.insert(low)
            out.append(NameCandidate(name: Transliterator.displayCase(clean), strong: strong))
        }
        for seg in segments {
            if let s = seg.speaker { add(s, true) }
            let text = seg.text
            // نص كله بحروف كبيرة: ما فينا نعتمد على الحرف الكبير
            guard !Transliterator.isMostlyUppercase(text) else { continue }

            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            let opts: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
            var tagged = Set<String>()
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: opts) { tag, range in
                let word = String(text[range])
                switch tag {
                case .some(.personalName): add(word, true); tagged.insert(word.lowercased())
                case .some(.placeName), .some(.organizationName): add(word, false); tagged.insert(word.lowercased())
                default: break
                }
                return true
            }

            // كلمة بحرف كبير مش بأول الجملة
            var sentenceStart = true
            for raw in text.split(separator: " ") {
                let w = String(raw)
                let core = w.trimmingCharacters(in: CharacterSet.punctuationCharacters)
                if !sentenceStart, let f = core.first, f.isUppercase, core.dropFirst().contains(where: { $0.isLowercase }),
                   !tagged.contains(core.lowercased()) {
                    add(core, false)
                }
                sentenceStart = w.last.map { ".!?…\"".contains($0) } ?? false
            }
        }
        return out
    }
}

// MARK: - حماية الأسماء أثناء الترجمة

/// نبدّل كل اسم باسم إنجليزي معروف تترجمه آبل دائمًا بنفس الشكل (Michael ← مايكل)،
/// ثم نرجع الاسم العربي الصحيح مكانه. الفعل يبقى بتذكيره/تأنيثه الصحيح.
enum NameShield {
    private static let male: [(String, [String])] = [
        ("Michael", ["مايكل", "ميخائيل", "ميكائيل", "ميشيل"]),
        ("Robert", ["روبرت"]),
        ("Thomas", ["توماس"]),
        ("Kevin", ["كيفن", "كيفين"]),
        ("Steven", ["ستيفن", "ستيفين"]),
        ("Brian", ["بريان", "براين"])
    ]
    private static let female: [(String, [String])] = [
        ("Jessica", ["جيسيكا", "جيسكا", "جسيكا"]),
        ("Linda", ["ليندا"]),
        ("Monica", ["مونيكا"]),
        ("Nancy", ["نانسي"]),
        ("Sandra", ["ساندرا"]),
        ("Karen", ["كارين", "كارن"])
    ]

    struct Shielded {
        var text: String
        var swaps: [(variants: [String], arabic: String, original: String)]
    }

    /// يرجع النص بعد تبديل الأسماء، أو nil إن ما في أسماء.
    static func shield(_ text: String, names: [NameEntry]) -> Shielded? {
        let usable = names.filter { $0.enabled && !$0.original.isEmpty }
            .sorted { $0.original.count > $1.original.count }    // «Lady Freya» قبل «Freya»
        guard !usable.isEmpty else { return nil }
        var out = text
        var swaps: [(variants: [String], arabic: String, original: String)] = []
        var malePool = male.filter { p in !text.localizedCaseInsensitiveContains(p.0) }
        var femalePool = female.filter { p in !text.localizedCaseInsensitiveContains(p.0) }
        for e in usable {
            let pattern = "(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: e.original) + "(?![A-Za-z])"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            guard re.firstMatch(in: out, range: range) != nil else { continue }
            guard let proxy = e.female ? (femalePool.isEmpty ? nil : femalePool.removeFirst())
                                       : (malePool.isEmpty ? nil : malePool.removeFirst()) else { continue }
            out = re.stringByReplacingMatches(in: out, range: range, withTemplate: proxy.0)
            swaps.append((proxy.1, e.arabic, e.original))
        }
        return swaps.isEmpty ? nil : Shielded(text: out, swaps: swaps)
    }

    /// يرجع الأسماء العربية؛ nil إذا الترجمة ضيّعت أحد الأسماء (نرجع للترجمة العادية).
    static func restore(_ translated: String, _ s: Shielded, latin: Bool = false) -> String? {
        var out = translated
        for swap in s.swaps {
            guard let v = swap.variants.sorted(by: { $0.count > $1.count }).first(where: { out.contains($0) }) else { return nil }
            out = latin ? swapLatin(out, variant: v, latin: swap.original)
                        : out.replacingOccurrences(of: v, with: swap.arabic)
        }
        return out
    }

    /// يحط الاسم الإنجليزي مكان الاسم البديل. حرف العطف أو الجر الملتصق بالبديل («ومايكل»، «لمايكل»)
    /// بينفصل عن الاسم الإنجليزي: «و Kratos»، «لـKratos».
    private static func swapLatin(_ text: String, variant: String, latin: String) -> String {
        let pattern = "(?<![\\p{L}\\p{M}])([وفبكل]?)" + NSRegularExpression.escapedPattern(for: variant)
        var out = text
        if let re = try? NSRegularExpression(pattern: pattern) {
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
                let prefix = m.range(at: 1).length > 0 ? ns.substring(with: m.range(at: 1)) : ""
                let glue = prefix.isEmpty ? "" : (prefix == "و" || prefix == "ف" ? " " : "ـ")
                out = (out as NSString).replacingCharacters(in: m.range, with: prefix + glue + latin)
            }
        }
        // لو بقي البديل ملصوق بكلمة تانية، منبدّله هو كمان
        return out.replacingOccurrences(of: variant, with: latin)
    }

    /// toArabic: إذا الترجمة العادية خلّت اسمًا بالإنجليزي، نكتبه بالعربي (للنطق بالدبلجة، أو إذا الأسماء بالعربي).
    /// غير هيك منرجّع شكل الاسم الإنجليزي متل ما هو باللعبة (Kratos مش kratos).
    static func patchLatin(_ translated: String, names: [NameEntry], toArabic: Bool = true) -> String {
        var out = translated
        for e in names where e.enabled {
            let pattern = "(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: e.original) + "(?![A-Za-z])"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: toArabic ? e.arabic : e.original))
        }
        return out
    }
}

// MARK: - كتابة الاسم الإنجليزي بالعربي

enum Transliterator {
    private static let digraphs: [(String, String)] = [
        ("tch", "تش"), ("sch", "ش"), ("sh", "ش"), ("ch", "تش"), ("th", "ث"), ("ph", "ف"), ("kh", "خ"),
        ("gh", "غ"), ("ck", "ك"), ("qu", "كو"), ("zh", "ج"), ("dj", "ج"), ("dh", "ذ"), ("oo", "و"),
        ("ou", "و"), ("ee", "ي"), ("ea", "ي"), ("ai", "اي"), ("ay", "اي"), ("ei", "اي"), ("ie", "ي"),
        ("au", "او"), ("aw", "او"), ("ow", "او"), ("oa", "و"), ("ue", "و"), ("ui", "وي"), ("oy", "وي")
    ]
    private static let consonants: [Character: String] = [
        "b": "ب", "d": "د", "f": "ف", "h": "ه", "j": "ج", "k": "ك", "l": "ل", "m": "م", "n": "ن",
        "p": "ب", "q": "ك", "r": "ر", "s": "س", "t": "ت", "v": "ف", "w": "و", "z": "ز", "x": "كس"
    ]

    static func arabic(_ name: String) -> String {
        name.split(whereSeparator: { $0 == " " || $0 == "-" })
            .map { word(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func word(_ raw: String) -> String {
        var w = Array(raw.lowercased().filter { $0.isLetter || $0.isNumber })
        guard !w.isEmpty else { return "" }
        var suffix = ""
        // نهايات شائعة: Parker ← باركر، Ashley ← أشلي
        if w.count > 3, Array(w.suffix(2)) == ["e", "r"] { w.removeLast(2); suffix = "ر" }
        else if w.count > 3, Array(w.suffix(2)) == ["e", "y"] { w.removeLast(2); suffix = "ي" }
        var out = ""
        var i = 0
        let n = w.count
        while i < n {
            let start = i == 0
            var matched = false
            for (d, a) in digraphs {
                let dc = Array(d)
                if i + dc.count <= n, Array(w[i..<(i + dc.count)]) == dc {
                    var ar = a
                    if start, let f = ar.first, "اوي".contains(f) {
                        ar = (f == "ا" ? "أ" : f == "و" ? "أو" : "إي") + String(ar.dropFirst())
                    }
                    out += ar
                    i += dc.count
                    matched = true
                    break
                }
            }
            if matched { continue }
            let c = w[i]
            let next: Character? = i + 1 < n ? w[i + 1] : nil
            let soft = next.map { "eiy".contains($0) } ?? false
            switch c {
            case "c": out += soft ? "س" : "ك"
            case "g": out += soft ? "ج" : "غ"
            case "a": out += start ? "أ" : "ا"
            case "e":
                if start { out += "إ" } else if i == n - 1 && n > 3 && suffix.isEmpty { } else { out += "ي" }
            case "i": out += start ? "إي" : "ي"
            case "o", "u": out += start ? "أو" : "و"
            case "y": out += "ي"
            default:
                if let a = consonants[c] { out += a } else if c.isNumber { out.append(c) }
            }
            i += 1
        }
        out += suffix
        // حرفان متتاليان متشابهان ← واحد (Ellie ← إلي)
        var result = ""
        for ch in out where ch != result.last { result.append(ch) }
        return result
    }

    static func isMostlyUppercase(_ s: String) -> Bool {
        let letters = s.filter { $0.isLetter }
        guard letters.count >= 4 else { return false }
        return Double(letters.filter { $0.isUppercase }.count) / Double(letters.count) > 0.8
    }

    /// «KRATOS» ← «Kratos».
    static func displayCase(_ s: String) -> String {
        isMostlyUppercase(s) || s == s.uppercased() ? s.capitalized : s
    }

    /// حوار بحروف كبيرة كله يترجم أسوأ؛ نحوله لحالة جملة عادية.
    static func sentenceCase(_ s: String) -> String {
        var out = ""
        var capNext = true
        for ch in s.lowercased() {
            if capNext, ch.isLetter { out += ch.uppercased(); capNext = false } else { out.append(ch) }
            if ".!?…".contains(ch) { capNext = true }
        }
        return out.replacingOccurrences(of: #"\bi\b"#, with: "I", options: .regularExpression)
            .replacingOccurrences(of: #"\bi'"#, with: "I'", options: .regularExpression)
    }
}
