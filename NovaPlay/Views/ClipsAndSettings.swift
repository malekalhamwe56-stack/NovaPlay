import SwiftUI
import AVFoundation

struct ClipsView: View {
    @EnvironmentObject var clips: ClipRecorder

    var body: some View {
        List {
            Section {
                Toggle("تفعيل مسجّل اللحظات", isOn: Binding(get: { clips.isBuffering }, set: { clips.setEnabled($0) }))
                    .tint(Theme.rose)
                Button {
                    clips.saveLastClip()
                } label: {
                    Label("احفظ آخر \(Int(ClipRecorder.clipSeconds)) ثانية الآن", systemImage: "square.and.arrow.down")
                }
                .disabled(!clips.isBuffering)
                if let msg = clips.message {
                    Text(msg).font(.footnote).foregroundStyle(Theme.cyan)
                }
            } footer: {
                Text("بعد التفعيل، اضغط زر التسجيل الأحمر أثناء اللعب، فتُحفظ آخر \(Int(ClipRecorder.clipSeconds)) ثانية في الصور بدون ما توقف اللعب.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("اللقطات")
    }
}

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var tester = ArabicDubber()

    var body: some View {
        Form {
            Section {
                Button {
                    settings.value.applyMaxQuality()
                } label: {
                    HStack {
                        Label("أعلى جودة ممكنة", systemImage: "sparkles.tv")
                        Spacer()
                        if settings.value.isMaxQuality {
                            Image(systemName: "checkmark").foregroundStyle(Theme.cyan)
                        }
                    }
                }
                Picker("الدقة من الجهاز", selection: $settings.value.streamResolution) {
                    Text("720p").tag(720); Text("1080p").tag(1080)
                }
                .pickerStyle(.segmented)
                Picker("الفريمات من الجهاز", selection: $settings.value.streamFPS) {
                    Text("30").tag(30); Text("60").tag(60)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading) {
                    Text("معدل البث: \(settings.value.streamBitrate / 1000) ميغابت/ث")
                    Slider(value: Binding(get: { Double(settings.value.streamBitrate) },
                                          set: { settings.value.streamBitrate = Int($0) }),
                           in: 5000...100000, step: 1000)
                }
                Toggle("ترميز H.265 (جودة أعلى)", isOn: $settings.value.streamHEVC)
            } header: {
                Text("جودة البث من البلايستيشن")
            } footer: {
                Text("البلايستيشن ما بيبعت أعلى من 1080p و60 فريم بالـ Remote Play. «أعلى جودة» = 1080p/60 بـ H.265 و40 ميغابت، وبعدها الآيفون بيرفع الصورة بـ MetalFX لدقة الشاشة أو النظارة الكاملة. إذا صار تقطيع على الواي فاي، نزّل المعدل لـ 25.")
            }

            Section {
                Toggle("اتصل عبر الإنترنت تلقائيًا خارج البيت", isOn: $settings.value.remoteAutoFallback)
                Toggle("فرض الاتصال عبر الإنترنت (للتجربة من البيت)", isOn: $settings.value.remoteForce)
                Toggle("استخدم خوادم PlayStation إن لم يتوفر غيرها", isOn: $settings.value.psnFallback)
                Picker("الدقة عبر الإنترنت", selection: $settings.value.remoteResolution) {
                    Text("720p").tag(720); Text("1080p").tag(1080)
                }
                .pickerStyle(.segmented)
                Picker("الفريمات عبر الإنترنت", selection: $settings.value.remoteFPS) {
                    Text("30").tag(30); Text("60").tag(60)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading) {
                    Text("معدل البث عبر الإنترنت: \(settings.value.remoteBitrate / 1000) ميغابت/ث")
                    Slider(value: Binding(get: { Double(settings.value.remoteBitrate) },
                                          set: { settings.value.remoteBitrate = Int($0) }),
                           in: 3000...50000, step: 1000)
                }
            } header: {
                Text("اللعب من خارج البيت")
            } footer: {
                Text("أسهل طريقة: سجّل دخول PlayStation من صفحة الأجهزة، فيعمل اللعب من أي مكان بدون إعداد الراوتر. أو أضف عنوانًا خارجيًا مع فتح المنافذ (⋯ ← العنوان الخارجي). المعدل يجب أن يكون أقل من سرعة الرفع (Upload) لإنترنت البيت. 720p و8 ميغابت خيار آمن على 5G.")
            }

            Section {
                Toggle("تشغيل المايك تلقائيًا عند بدء اللعب", isOn: $settings.value.micAutoOn)
            } header: {
                Text("الدردشة الصوتية")
            } footer: {
                Text("زر المايك موجود في لوحة التحكم السريع أثناء اللعب. يعمل مع مايك الآيفون أو السماعات، مع إلغاء الصدى.")
            }

            Section {
                Toggle("إعدادات خاصة لكل لعبة", isOn: $settings.value.gameProfiles)
                NavigationLink("الألعاب المحفوظة (\(GameProfiles.shared.profiles.count))") { GameProfilesList() }
            } header: {
                Text("ملف لكل لعبة")
            } footer: {
                Text("التطبيق يعرف اللعبة المشغّلة ويحفظ إعداداتها (الترقية، الفريمات، الترجمة، المؤشر، الاهتزاز) ويرجعها تلقائيًا في المرة القادمة.")
            }

            Section {
                Picker("نوع الشاشة الخارجية", selection: $settings.value.externalMode) {
                    Text("نظارة XR").tag(0); Text("تلفزيون").tag(1)
                }
                .pickerStyle(.segmented)
                if settings.value.externalMode == 1 {
                    VStack(alignment: .leading) {
                        Text("هامش الأطراف: \(Int(settings.value.tvOverscan * 100))٪")
                        Slider(value: $settings.value.tvOverscan, in: 0...0.08, step: 0.01)
                    }
                }
            } header: {
                Text("التلفزيون و AirPlay")
            } footer: {
                Text("وصّل الآيفون بالتلفزيون بكابل USB‑C إلى HDMI، أو من مركز التحكم ← انعكاس الشاشة إلى Apple TV أو تلفزيون يدعم AirPlay. الصورة تظهر على التلفزيون بدقته الكاملة، والآيفون يصير لوحة تحكم.")
            }

            Section {
                Toggle("الاهتزاز", isOn: $settings.value.hapticsEnabled)
                VStack(alignment: .leading) {
                    Text("قوة الاهتزاز: \(Int(settings.value.hapticsStrength * 100))٪")
                    Slider(value: $settings.value.hapticsStrength, in: 0...1.5, step: 0.05)
                }
                .disabled(!settings.value.hapticsEnabled)
                Toggle("اهتزاز الآيفون إن لم تدعم اليد الاهتزاز", isOn: $settings.value.phoneRumble)
                    .disabled(!settings.value.hapticsEnabled)
                Toggle("الأزرار التكيفية L2 / R2", isOn: $settings.value.adaptiveTriggers)
                VStack(alignment: .leading) {
                    Text("قوة مقاومة الأزرار: \(Int(settings.value.triggerStrength * 100))٪")
                    Slider(value: $settings.value.triggerStrength, in: 0.1...1, step: 0.05)
                }
                .disabled(!settings.value.adaptiveTriggers)
            } header: {
                Text("الاهتزاز والأزرار التكيفية")
            } footer: {
                Text("مع يد DualSense: اهتزاز دقيق لكل جهة ومقاومة الزنادين كما تصممها اللعبة (شد القوس، الفرامل، السلاح). الأيادي الأخرى تحصل على اهتزاز عادي. التغييرات تُطبق من الجلسة التالية.")
            }

            Section {
                Toggle("ترقية الدقة (MetalFX)", isOn: $settings.value.upscale)
                Picker("جودة الترقية", selection: $settings.value.upscaleQuality) {
                    Text("متوازنة").tag(0); Text("قصوى").tag(1)
                }
                .pickerStyle(.segmented)
                .disabled(!settings.value.upscale)
                Toggle(isOn: $settings.value.appleUpscale) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ترقية لـ 4K بذكاء Apple (تجريبي)")
                        Text("نموذج على المحرك العصبي بيرجّع تفاصيل بدل ما ينعّم بس. بيفحص جهازك أول اللعب وبيرجع لـ MetalFX إذا ما لحّق.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!settings.value.upscale)
                Toggle("توليد الفريمات", isOn: $settings.value.frameGen)
                Toggle(isOn: $settings.value.appleFrameGen) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("توليد الفريمات بذكاء Apple (تجريبي)")
                        Text("نموذج على المحرك العصبي، أدق بالحركة السريعة. بيفحص جهازك أول اللعب وبيرجع للعادي إذا ما لحّق.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!settings.value.frameGen)
                Toggle("حماية الحرارة والبطارية", isOn: $settings.value.thermalAware)
                VStack(alignment: .leading) {
                    Text("حدة الصورة: \(settings.value.sharpen, specifier: "%.2f")")
                    Slider(value: $settings.value.sharpen, in: 0...1)
                }
                NavigationLink { PictureSettingsView() } label: {
                    LabeledContent("ألوان الصورة والسطوع",
                                   value: PictureGrade.preset(settings.value.picturePreset)?.title ?? "مخصص")
                }
            } header: {
                Text("الأداء والصورة")
            } footer: {
                Text("«قصوى»: الترقية بترسم الصورة بضعف دقة الشاشة وبعدين بتنعّمها، فبتطلع الحواف والنصوص أنعم وأوضح (خاصة مع تصحيح ألوان النظارة)، مع حدة ذكية ما بتعمل هالات. بتسخّن أكتر شوي، وحماية الحرارة بترجعها متوازنة لحالها إذا لزم. توليد الفريمات يضاعف السلاسة لكنه يضيف تأخير فريم واحد تقريبًا.")
            }

            Section {
                Toggle("الترجمة الفورية", isOn: $settings.value.translate)
                NavigationLink("تحكم الترجمة: المنطقة، المكان، الشكل") { TranslationSettingsView() }
                NavigationLink { NamesView() } label: {
                    LabeledContent("أسماء الشخصيات", value: "\(NameGlossary.shared.active.count)")
                }
            } header: {
                Text("الترجمة")
            } footer: {
                Text("القراءة من أسفل الشاشة أسرع وأدق للحوارات، ومن كل الشاشة للقوائم والرسائل. أثناء اللعب افتح «تحكم الترجمة» من اللوحة لتحدد المنطقة بإيدك وتسحب الترجمة لأي مكان. أول مرة سيطلب منك الآيفون تنزيل اللغة العربية للترجمة بدون إنترنت.")
            }

            Section {
                Toggle("الدبلجة العربية", isOn: $settings.value.dub)
                Picker("الصوت", selection: $settings.value.dubVoiceID) {
                    Text("تلقائي (أفضل صوت مثبت)").tag("")
                    ForEach(voices, id: \.identifier) { v in
                        Text("\(v.name) · \(qualityName(v.quality))").tag(v.identifier)
                    }
                }
                VStack(alignment: .leading) {
                    Text("سرعة الكلام")
                    Slider(value: $settings.value.dubRate, in: 0.4...0.62)
                }
                Button("جرّب الصوت") { tester.speak("أهلًا بك في نوفا بلاي. الجسر لن يحملنا معًا، اعبر أولًا.") }
            } header: {
                Text("الدبلجة")
            } footer: {
                Text("لصوت أوضح وأطبع: إعدادات الآيفون ← تسهيلات الاستخدام ← المحتوى المنطوق ← الأصوات ← العربية، ونزّل صوتًا «محسّنًا».")
            }

            Section("مؤشر التصويب") {
                Toggle("إظهار المؤشر", isOn: $settings.value.crosshair)
                Picker("اللون", selection: $settings.value.crosshairColor) {
                    Text("سماوي").tag(0); Text("أخضر").tag(1); Text("أحمر").tag(2); Text("أبيض").tag(3)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading) {
                    Text("الحجم")
                    Slider(value: $settings.value.crosshairSize, in: 10...40)
                }
            }

            Section("حول") {
                LabeledContent("الإصدار", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                Text("NOVA Play تطبيق مستقل وغير تابع لشركة Sony.").font(.footnote).foregroundStyle(Theme.muted)
                Link("الاتصال بالجهاز عبر chiaki-ng (AGPL-3.0)", destination: URL(string: "https://github.com/streetpea/chiaki-ng")!)
                    .font(.footnote)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("الإعدادات")
        .onAppear { voices = ArabicDubber.arabicVoices }
    }

    private func qualityName(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium: return "ممتاز"
        case .enhanced: return "محسّن"
        default: return "عادي"
        }
    }
}

/// قائمة الألعاب التي لها إعدادات محفوظة.
private struct GameProfilesList: View {
    @ObservedObject private var profiles = GameProfiles.shared

    var body: some View {
        List {
            if profiles.profiles.isEmpty {
                Text("لا توجد ألعاب بعد. ابدأ اللعب على جهازك وسيُحفظ ملف لكل لعبة تلقائيًا.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(profiles.profiles.sorted { $0.value.name < $1.value.name }, id: \.key) { id, p in
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.name).font(.subheadline.weight(.semibold))
                    Text([p.upscale ? "ترقية" : nil, p.frameGen ? "فريمات" : nil, p.translate ? "ترجمة" : nil,
                          p.dub ? "دبلجة" : nil, p.crosshair ? "مؤشر" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                .swipeActions { Button("حذف", role: .destructive) { profiles.delete(id) } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("ملف لكل لعبة")
    }
}
