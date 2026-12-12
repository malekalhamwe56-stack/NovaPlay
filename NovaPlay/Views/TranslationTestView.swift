import SwiftUI
import Translation
import UniformTypeIdentifiers

/// اختبار ترجمة آبل على عيّنة سطور: بيعرض الترجمة ووقت كل سطر، وبعدين سرعة الترجمة الدفعية
/// (المقصودة للترجمة المسبقة). نفس العيّنة بتنرفع على دفتر Colab لمقارنة الموديلات التانية.
struct TranslationTestView: View {
    private struct Row: Identifiable {
        let id: Int
        let english: String
        let arabic: String
        let ms: Double
    }

    @State private var lines: [String] = []
    @State private var rows: [Row] = []
    @State private var running = false
    @State private var picking = false
    @State private var message = ""
    @State private var batchInfo = ""
    @State private var copied = false
    @State private var langConfig: TranslationSession.Configuration?

    private var averageMs: Double {
        rows.isEmpty ? 0 : rows.map(\.ms).reduce(0, +) / Double(rows.count)
    }

    var body: some View {
        Form {
            Section {
                Button(lines.isEmpty ? "اختار ملف العيّنة" : "اختار ملف تاني") { picking = true }
                    .disabled(running)
                if !lines.isEmpty {
                    LabeledContent("عدد الأسطر", value: "\(lines.count)")
                    Button(running ? "عم يترجم…" : "ابدأ الاختبار") {
                        Task { await run() }
                    }
                    .disabled(running)
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(Theme.amber)
                }
                if message.contains("نزّل") {
                    Button("نزّل اللغة العربية") {
                        langConfig = TranslationSession.Configuration(source: Locale.Language(identifier: "en"),
                                                                      target: Locale.Language(identifier: "ar"))
                    }
                }
            } header: {
                Text("عيّنة الاختبار")
            } footer: {
                Text("اختار ملف gta6_sample_100.txt (سطر إنجليزي بكل سطر). الاختبار بيترجم كل سطر لحاله ويقيس وقته (متل الترجمة الحية)، وبعدين كل السطور دفعة وحدة (متل الترجمة المسبقة).")
            }

            if !rows.isEmpty {
                Section {
                    LabeledContent("متوسط الوقت لكل سطر", value: "\(Int(averageMs.rounded())) ملّي ثانية")
                    if !batchInfo.isEmpty { Text(batchInfo).font(.callout) }
                    Button(copied ? "تم النسخ ✓" : "انسخ النتائج") {
                        let text = rows.map { "\($0.english)\t\($0.arabic)\t\(Int($0.ms.rounded()))" }.joined(separator: "\n")
                        UIPasteboard.general.string = text
                        copied = true
                    }
                } header: {
                    Text("النتيجة")
                }

                Section {
                    ForEach(rows) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.english)
                                .font(.caption)
                                .foregroundStyle(Theme.sub)
                                .environment(\.layoutDirection, .leftToRight)
                            Text(r.arabic)
                                .font(.body)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .multilineTextAlignment(.trailing)
                                .environment(\.layoutDirection, .rightToLeft)
                            Text("\(Int(r.ms.rounded())) ملّي ثانية")
                                .font(.caption2)
                                .foregroundStyle(Theme.sub)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("الترجمة")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("اختبار الترجمة")
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [.plainText, .text, .data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    lines = text.split(whereSeparator: { $0.isNewline })
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .prefix(300)
                        .map { String($0) }
                    rows = []
                    batchInfo = ""
                    message = lines.isEmpty ? "الملف فاضي" : ""
                } else {
                    message = "ما قدرت أقرا الملف"
                }
            case .failure(let e):
                message = e.localizedDescription
            }
        }
        .translationTask(langConfig) { session in
            try? await session.prepareTranslation()
            await MainActor.run {
                langConfig = nil
                message = ""
            }
        }
    }

    @MainActor
    private func run() async {
        guard !lines.isEmpty, !running else { return }
        running = true
        copied = false
        rows = []
        batchInfo = ""
        message = ""
        defer { running = false }

        let en = Locale.Language(identifier: "en")
        let ar = Locale.Language(identifier: "ar")
        guard await LanguageAvailability().status(from: en, to: ar) == .installed else {
            message = "نزّل اللغة العربية أولًا ثم أعد الاختبار"
            return
        }
        let session = TranslationSession(installedSource: en, target: ar)
        _ = try? await session.translate("Hello").targetText   // تسخين: أول طلب دايمًا أبطأ

        for (i, line) in lines.enumerated() {
            let t0 = CFAbsoluteTimeGetCurrent()
            let out = try? await session.translate(line).targetText
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            rows.append(Row(id: i, english: line, arabic: out ?? "— فشلت الترجمة —", ms: ms))
        }

        let requests = lines.enumerated().map { i, line in
            TranslationSession.Request(sourceText: line, clientIdentifier: String(i))
        }
        let t1 = CFAbsoluteTimeGetCurrent()
        let responses = try? await session.translations(from: requests)
        let secs = CFAbsoluteTimeGetCurrent() - t1
        if let responses, secs > 0 {
            let perMinute = Int((Double(responses.count) / secs * 60).rounded())
            batchInfo = "دفعة وحدة: \(responses.count) سطر بـ \(String(format: "%.1f", secs)) ثانية، يعني حوالي \(perMinute) سطر بالدقيقة."
        } else {
            batchInfo = "فشلت الترجمة الدفعية."
        }
    }
}
