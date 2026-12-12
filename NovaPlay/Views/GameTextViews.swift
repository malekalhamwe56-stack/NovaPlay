import SwiftUI
import Translation
import UniformTypeIdentifiers

/// شاشة «نص اللعبة»: استيراد ملف الجمل (en-US.tsv) وتجهيز ترجمته مسبقًا على الجهاز.
struct GameTextView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var store = GameText.shared
    @ObservedObject private var worker = GameTextTranslator.shared
    @State private var picking = false
    @State private var errorText: String?
    @State private var confirmWipe = false
    @State private var langStatus: LanguageAvailability.Status?
    @State private var langConfig: TranslationSession.Configuration?

    private var importing: Bool { store.progress != nil }

    private var running: Bool {
        switch worker.state {
        case .running, .waiting: return true
        default: return false
        }
    }

    private static func count(_ n: Int) -> String {
        n.formatted(.number.grouping(.automatic))
    }

    private var remainingText: String {
        guard worker.perMinute > 0, store.stats.pending > 0 else { return "" }
        let minutes = Double(store.stats.pending) / Double(worker.perMinute)
        if minutes < 90 { return "حوالي \(Int(minutes.rounded())) دقيقة" }
        let hours = minutes / 60
        if hours < 48 { return "حوالي \(Int(hours.rounded())) ساعة" }
        return "حوالي \(Int((hours / 24).rounded())) يوم"
    }

    private var stateText: String {
        switch worker.state {
        case .idle: return store.stats.imported ? "واقف" : "—"
        case .running: return "عم يترجم"
        case .waiting(let why): return why
        case .needLanguage: return "لازم تنزّل اللغة العربية أولًا"
        case .finished: return "خلص ✓"
        }
    }

    var body: some View {
        Form {
            Section {
                NavigationLink { TranslationTestView() } label: {
                    Text("اختبار جودة وسرعة الترجمة")
                }
            } footer: {
                Text("بيترجم عيّنة سطور بآبل على جهازك وبيقيس السرعة، لنقارنها مع موديلات تانية.")
            }
            fileSection
            if store.stats.imported && !importing {
                pretranslateSection
                optionsSection
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("نص اللعبة")
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [.tabSeparatedText, .plainText, .text, .data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                errorText = nil
                Task {
                    let err = await store.importFile(url)
                    await MainActor.run { errorText = err }
                }
            case .failure(let e):
                errorText = e.localizedDescription
            }
        }
        .translationTask(langConfig) { session in
            try? await session.prepareTranslation()
            let status = await LanguageAvailability().status(from: Locale.Language(identifier: "en"),
                                                             to: Locale.Language(identifier: "ar"))
            await MainActor.run {
                langStatus = status
                langConfig = nil
            }
        }
        .task {
            langStatus = await LanguageAvailability().status(from: Locale.Language(identifier: "en"),
                                                             to: Locale.Language(identifier: "ar"))
        }
        .onAppear {
            if worker.isBulkOn { UIApplication.shared.isIdleTimerDisabled = true }
        }
        .alert("مسح نص اللعبة؟", isPresented: $confirmWipe) {
            Button("امسح", role: .destructive) {
                GameTextTranslator.shared.setBulk(false)
                Task { await store.wipe() }
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("بيمسح الفهرس والترجمات المحضّرة من الجهاز. الملف الأصلي ما بيتأثر.")
        }
    }

    // MARK: الأقسام

    private var fileSection: some View {
        Section {
            if importing {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: store.progress ?? 0)
                    Text(store.phase.isEmpty ? "جارٍ الاستيراد…" : store.phase)
                        .font(.caption).foregroundStyle(Theme.sub)
                }
            } else if store.stats.imported {
                LabeledContent("الملف", value: store.stats.fileName)
                LabeledContent("جمل فريدة", value: Self.count(store.stats.unique))
                LabeledContent("حجمه على الجهاز", value: "\(store.stats.sizeMB) ميغا")
            }
            Button(store.stats.imported ? "استورد ملف تاني" : "استورد en-US.tsv") { picking = true }
                .disabled(importing || running)
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(Theme.amber)
            }
            if store.stats.imported && !importing {
                Button("امسح نص اللعبة من الجهاز", role: .destructive) { confirmWipe = true }
                    .disabled(running)
            }
        } header: {
            Text("ملف النص")
        } footer: {
            Text("اختار ملف en-US.tsv من تطبيق «الملفات». الملف بيتحوّل لفهرس داخل التطبيق على جهازك وما بيتنقل لأي مكان. الاستيراد بياخد كم دقيقة، وخلّي التطبيق مفتوح.")
        }
    }

    private var pretranslateSection: some View {
        Section {
            ProgressView(value: Double(store.stats.translated),
                         total: Double(max(1, store.stats.translated + store.stats.pending)))
            LabeledContent("جاهز بالعربي", value: Self.count(store.stats.translated))
            LabeledContent("باقي", value: Self.count(store.stats.pending))
            LabeledContent("الحالة", value: stateText)
            if running && worker.perMinute > 0 {
                LabeledContent("السرعة", value: "\(Self.count(worker.perMinute)) سطر بالدقيقة")
                if !remainingText.isEmpty { LabeledContent("المتبقي", value: remainingText) }
            }
            if langStatus != nil && langStatus != .installed {
                Button("نزّل اللغة العربية للترجمة") {
                    langConfig = TranslationSession.Configuration(source: Locale.Language(identifier: "en"),
                                                                  target: Locale.Language(identifier: "ar"))
                }
            }
            Button(running ? "وقّف التجهيز" : "جهّز الترجمة") {
                GameTextTranslator.shared.setBulk(!running)
            }
            .disabled(store.stats.pending == 0 && !running)
        } header: {
            Text("تجهيز الترجمة مسبقًا")
        } footer: {
            Text("بيترجم الجمل بالخلفية بالترتيب: القوائم والتعليمات أولًا، بعدين الحوار، وآخر شي رسائل الجوال. السرعة بتنقاس على جهازك وبتظهر فوق. بيحتاج التطبيق مفتوح والشاشة شغّالة (منمنعها تنطفي)، وبيصرف بطارية وبيسخّن، فوصّل الشاحن. كل ما تلعب، الأسطر القريبة من يلي عم تشوفه بتنترجم بأولوية.")
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle("استعمل نص اللعبة بالترجمة", isOn: $settings.value.gameTextOn)
            Toggle("كمّل التجهيز حتى بدون شاحن", isOn: $settings.value.gameTextOnBattery)
        } footer: {
            Text("مع «استعمل نص اللعبة»، الجملة الموجودة بالملف بتطلع ترجمتها فورًا، وإذا الشاشة قرت حرف غلط بيتصحّح من الملف. الجمل يلي فيها أرقام أو أسماء بتنملى وقت اللعب (مثل ~1~) ما بتدخل الفهرس وبتنترجم عادي.")
        }
    }
}
