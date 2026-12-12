import Foundation

// ───────────────────────────────────────────────────────────────
//  ذاكرة الترجمة: كل جملة انترجمت مرة بتنحفظ للعبة على الجهاز،
//  وبتطلع فورًا كل مرة بعدها (حتى بجلسة تانية). كمان قاموس جاهز لكلمات القوائم.
// ───────────────────────────────────────────────────────────────

final class TranslationMemory {
    static let shared = TranslationMemory()

    private struct Entry: Codable {
        var a: String      // الترجمة (مع الأسماء بالعربي)
        var s: String      // بصمة الأسماء وقت الترجمة: إذا تغيّرت كتابة اسم تنعاد الترجمة
    }

    private let lock = NSLock()
    private var key = "_all"
    private var table: [String: Entry] = [:]
    private var dirty = false
    private var saveScheduled = false
    private let io = DispatchQueue(label: "nova.tm", qos: .utility)
    private let maxEntries = 30_000

    private init() {
        load("_all")
    }

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TranslationMemory")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func file(_ key: String) -> URL {
        let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return dir.appendingPathComponent(String(safe.prefix(60)) + ".json")
    }

    /// كل لعبة إلها ذاكرتها. بدون لعبة معروفة: ذاكرة عامة.
    func setGame(_ id: String?) {
        let k = (id?.isEmpty == false) ? id! : "_all"
        lock.lock()
        let same = k == key
        lock.unlock()
        if same { return }
        flush()
        load(k)
    }

    private func load(_ k: String) {
        lock.lock(); key = k; table = [:]; lock.unlock()
        io.async {
            guard let data = try? Data(contentsOf: Self.file(k)),
                  let t = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
            self.lock.lock()
            if self.key == k {
                // ما نمسح شي انترجم بالثواني يلي كان الملف عم ينقرا فيها
                self.table.merge(t) { new, _ in new }
            }
            self.lock.unlock()
        }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return table.count }

    static func norm(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// بصمة الأسماء الموجودة بالنص: «Atreus=أتريوس|Kratos=كراتوس».
    static func signature(_ text: String, names: [NameEntry]) -> String {
        let low = text.lowercased()
        let latin = AppSettings.shared.current.namesLatin
        // وضع الأسماء بالإنجليزي له بصمة غير: ترجمات قديمة بأسماء عربية ما بتنعرض
        return names.filter { $0.enabled && low.contains($0.original.lowercased()) }
            .map { latin ? "\($0.original.lowercased())=@\($0.original)" : "\($0.original.lowercased())=\($0.arabic)" }
            .sorted()
            .joined(separator: "|")
    }

    func lookup(_ text: String, names: [NameEntry]) -> String? {
        let k = Self.norm(text)
        lock.lock()
        let e = table[k]
        lock.unlock()
        guard let e, e.s == Self.signature(text, names: names) else { return nil }
        return e.a
    }

    /// بدون التحقق من الأسماء: هل انترجم هالنص قبل؟ (ليظهر فورًا بدون انتظار ثبات القراءة)
    func knows(_ text: String) -> Bool {
        let k = Self.norm(text)
        lock.lock(); defer { lock.unlock() }
        return table[k] != nil || UIPhrases.lookup(text) != nil
    }

    func store(_ text: String, arabic: String, names: [NameEntry]) {
        let k = Self.norm(text)
        guard k.count >= 2, !arabic.isEmpty else { return }
        lock.lock()
        if table.count >= maxEntries {
            // نحذف عشر الذاكرة (الأقدم غير معروف، فنحذف عشوائيًا)
            for k in table.keys.prefix(maxEntries / 10) { table[k] = nil }
        }
        table[k] = Entry(a: arabic, s: Self.signature(text, names: names))
        dirty = true
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        if schedule {
            io.asyncAfter(deadline: .now() + 5) { [weak self] in self?.flush() }
        }
    }

    func clearCurrent() {
        lock.lock()
        table = [:]
        let k = key
        lock.unlock()
        io.async { try? FileManager.default.removeItem(at: Self.file(k)) }
    }

    /// يحفظ على الجهاز (من أي خيط).
    func flush() {
        lock.lock()
        saveScheduled = false
        guard dirty else { lock.unlock(); return }
        dirty = false
        let snapshot = table
        let k = key
        lock.unlock()
        io.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: Self.file(k), options: .atomic)
            }
        }
    }
}

// MARK: - قاموس جاهز لنصوص القوائم والأزرار (ترجمة فورية ودقيقة)

enum UIPhrases {
    static func lookup(_ text: String) -> String? {
        let k = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "'" }
            .split(separator: " ").joined(separator: " ")
        guard !k.isEmpty else { return nil }
        return table[k]
    }

    private static let table: [String: String] = [
        // القوائم
        "resume": "متابعة", "resume game": "متابعة اللعب", "continue": "متابعة", "new game": "لعبة جديدة",
        "load game": "تحميل لعبة", "load": "تحميل", "save": "حفظ", "save game": "حفظ اللعبة",
        "options": "الخيارات", "settings": "الإعدادات", "quit": "خروج", "quit game": "الخروج من اللعبة",
        "quit to main menu": "الخروج للقائمة الرئيسية", "main menu": "القائمة الرئيسية", "exit": "خروج",
        "back": "رجوع", "select": "اختيار", "confirm": "تأكيد", "cancel": "إلغاء", "accept": "قبول",
        "yes": "نعم", "no": "لا", "ok": "موافق", "apply": "تطبيق", "default": "افتراضي", "reset": "إعادة ضبط",
        "reset to default": "إعادة الضبط الافتراضي", "close": "إغلاق", "next": "التالي", "previous": "السابق",
        "skip": "تخطي", "hold to skip": "اضغط مطولًا للتخطي", "pause": "إيقاف مؤقت", "paused": "متوقف مؤقتًا",
        "loading": "جارٍ التحميل", "saving": "جارٍ الحفظ", "autosaving": "حفظ تلقائي",
        "retry": "إعادة المحاولة", "retry checkpoint": "إعادة من نقطة الحفظ", "restart checkpoint": "إعادة من نقطة الحفظ",
        "restart mission": "إعادة المهمة", "quit mission": "الخروج من المهمة", "restart": "إعادة",
        "restart level": "إعادة المرحلة", "restart encounter": "إعادة المواجهة", "mission failed": "فشلت المهمة",
        "mission passed": "نجحت المهمة", "mission complete": "اكتملت المهمة", "wasted": "انتهيت",
        "busted": "انقبض عليك", "game over": "انتهت اللعبة", "you died": "متّ", "checkpoint": "نقطة حفظ",
        "objective": "الهدف", "objectives": "الأهداف", "new objective": "هدف جديد", "objective updated": "تحدّث الهدف",
        "quest": "مهمة", "quests": "المهام", "side quest": "مهمة جانبية", "main quest": "المهمة الرئيسية",
        "map": "الخريطة", "inventory": "الحقيبة", "skills": "المهارات", "skill tree": "شجرة المهارات",
        "equipment": "العتاد", "weapons": "الأسلحة", "upgrade": "ترقية", "upgrades": "الترقيات", "craft": "صنع",
        "crafting": "الصناعة", "journal": "السجل", "codex": "الموسوعة", "collectibles": "المقتنيات",
        "stats": "الإحصائيات", "statistics": "الإحصائيات", "brief": "الملخص", "help": "مساعدة", "tutorial": "شرح",
        "photo mode": "وضع التصوير", "photo studio": "استوديو التصوير", "gallery": "المعرض", "store": "المتجر",
        "online": "أونلاين", "story mode": "وضع القصة", "difficulty": "الصعوبة", "easy": "سهل", "normal": "عادي",
        "hard": "صعب", "very hard": "صعب جدًا", "graphics": "الرسوميات", "display": "العرض", "audio": "الصوت",
        "controls": "التحكم", "controller": "يد التحكم", "accessibility": "إمكانية الوصول", "gameplay": "أسلوب اللعب",
        "language": "اللغة", "subtitles": "الترجمة", "subtitle size": "حجم الترجمة", "speaker names": "أسماء المتحدثين",
        "brightness": "السطوع", "camera": "الكاميرا", "invert y axis": "عكس المحور العمودي", "vibration": "الاهتزاز",
        "on": "تشغيل", "off": "إيقاف", "enabled": "مفعّل", "disabled": "معطّل", "low": "منخفض", "medium": "متوسط",
        "high": "مرتفع", "ultra": "فائق", "volume": "مستوى الصوت", "master volume": "الصوت العام",
        "music": "الموسيقى", "dialogue": "الحوار", "sound effects": "المؤثرات الصوتية",
        // أزرار وتفاعلات
        "interact": "تفاعل", "talk": "تحدّث", "open": "فتح", "pick up": "التقاط", "take": "أخذ", "use": "استخدام",
        "enter": "دخول", "enter vehicle": "ركوب السيارة", "exit vehicle": "النزول من السيارة", "get in": "اركب",
        "get out": "انزل", "climb": "تسلّق", "jump": "قفز", "crouch": "انحناء", "sprint": "ركض", "aim": "تصويب",
        "shoot": "إطلاق", "reload": "إعادة تعبئة", "attack": "هجوم", "heavy attack": "هجوم قوي",
        "light attack": "هجوم خفيف", "block": "صد", "parry": "تفادٍ بالصد", "dodge": "مراوغة", "heal": "علاج",
        "search": "بحث", "loot": "نهب", "buy": "شراء", "sell": "بيع", "call": "اتصال", "answer": "رد",
        "decline": "رفض", "hang up": "إنهاء المكالمة", "send": "إرسال", "reply": "رد", "contacts": "جهات الاتصال",
        "messages": "الرسائل", "new message": "رسالة جديدة", "missed call": "مكالمة فائتة", "incoming call": "مكالمة واردة",
        "zoom": "تقريب", "rotate": "تدوير", "move": "تحريك", "navigate": "تنقّل", "scroll": "تمرير",
        "set waypoint": "تحديد وجهة", "remove waypoint": "إزالة الوجهة", "fast travel": "انتقال سريع",
        "legend": "دليل الرموز", "filter": "تصفية", "sort": "ترتيب", "details": "التفاصيل", "equip": "تجهيز",
        "unequip": "إزالة", "discard": "رمي", "inspect": "فحص", "compare": "مقارنة", "view": "عرض",
        "press any button": "اضغط أي زر", "press any button to continue": "اضغط أي زر للمتابعة",
        "press to continue": "اضغط للمتابعة", "hold": "اضغط مطولًا", "tap": "اضغط", "toggle": "تبديل",
    ]
}
