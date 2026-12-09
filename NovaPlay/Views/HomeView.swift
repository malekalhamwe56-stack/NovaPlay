import SwiftUI

struct HomeView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine
    @EnvironmentObject var system: SystemMonitor

    @State private var showPicker = false
    @State private var pendingSource: StreamSource?
    @State private var showStream = false

    private var engineLabel: String {
        let n = (settings.value.upscale ? 1 : 0) + (settings.value.frameGen ? 1 : 0)
        return n == 2 ? "Ultra" : n == 1 ? "Boost" : "Native"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                header
                HeroView(engineLabel: engineLabel, refreshRate: system.maxFPS)
                    .frame(height: 330)
                titleBlock
                AIEngineCard()
                NavigationLink { XRView() } label: { XRBanner() }
                    .buttonStyle(.plain)
                FeaturesGrid()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showPicker, onDismiss: {
            if let src = pendingSource {
                pendingSource = nil
                engine.start(src)
                showStream = true
            }
        }) {
            SourcePickerView { src in
                pendingSource = src
                showPicker = false
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $showStream, onDismiss: { engine.stop() }) {
            StreamView()
        }
        .onReceive(AppActions.shared.$pendingPlay) { request in
            // طلب لعب من Siri أو الودجت
            guard let request else { return }
            AppActions.shared.pendingPlay = nil
            let list = PairedConsoles.shared.list
            guard let console = list.first(where: { $0.id == request }) ?? list.first else {
                showPicker = true
                return
            }
            guard !showStream else { return }
            engine.start(PS5StreamSource(console: console))
            showStream = true
        }
    }

    private var header: some View {
        HStack {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.bg)
                    .frame(width: 36, height: 36)
                    .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 11))
                (Text("NOVA").foregroundStyle(Theme.text) + Text(" PLAY").foregroundStyle(Theme.cyan))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .tracking(2)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(system.network == "Wi‑Fi" ? Theme.cyan : Theme.amber).frame(width: 7, height: 7)
                Text(system.network).font(.caption).foregroundStyle(Theme.ice)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(hex: 0x0F1A22), in: Capsule())
            .overlay(Capsule().stroke(Color(hex: 0x1E3A48)))
        }
        .padding(.top, 8)
    }

    private var titleBlock: some View {
        VStack(spacing: 12) {
            (Text("العب بلا حدود\n") + Text("بدقة 4K و120 فريم").foregroundStyle(Theme.cyan))
                .font(.system(size: 32, weight: .bold))
                .multilineTextAlignment(.center)
            Text("ترقية دقة وتوليد فريمات بالذكاء الاصطناعي، مع ترجمة ودبلجة عربية فورية على جهازك.")
                .font(.subheadline)
                .foregroundStyle(Theme.sub)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button { showPicker = true } label: {
                    Label("ابدأ اللعب", systemImage: "play.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 16))
                        .shadow(color: Theme.cyan.opacity(0.3), radius: 16, y: 8)
                }
                NavigationLink { SettingsView() } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.title3)
                        .foregroundStyle(Theme.text)
                        .frame(width: 54, height: 54)
                        .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.borderHi))
                }
                .accessibilityLabel("إعدادات الجودة")
            }
            .padding(.top, 8)
        }
    }
}

struct AIEngineCard: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("محرّك الذكاء الاصطناعي").font(.headline)
                Spacer()
                Text("على الجهاز · بدون إنترنت").font(.caption).foregroundStyle(Theme.muted)
            }
            .padding(.bottom, 10)
            row("4K", "ترقية الدقة بالذكاء الاصطناعي", "MetalFX حتى دقة الشاشة الكاملة", Theme.cyan, $settings.value.upscale)
            row("FG", "توليد الفريمات", "60 ← 120 فريم · يضيف تأخيرًا بسيطًا", Theme.violet, $settings.value.frameGen)
            row("ع", "ترجمة فورية للعربية", "نصوص وحوارات اللعبة على الشاشة", Theme.mint, $settings.value.translate)
            row("DB", "دبلجة عربية", "صوت عربي للحوارات المترجمة", Theme.amber, $settings.value.dub)
        }
        .padding(18)
        .novaCard(radius: 24)
    }

    private func row(_ code: String, _ title: String, _ sub: String, _ color: Color, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            HStack(spacing: 12) {
                IconTile(text: code, color: binding.wrappedValue ? color : Color(hex: 0x2A3142))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(sub).font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
        .tint(color)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

struct XRBanner: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "eyeglasses")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Theme.bg)
                .frame(width: 52, height: 52)
                .background(LinearGradient(colors: [Theme.rose, Theme.violet, Theme.cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 3) {
                Text("العب على نظارة Beast XR").font(.headline)
                Text("شاشة حتى 200 إنش وتصحيح الحواف الحمراء والزرقاء")
                    .font(.caption).foregroundStyle(Theme.sub)
            }
            Spacer()
            Image(systemName: "chevron.left").foregroundStyle(Theme.cyan)
        }
        .padding(16)
        .background(LinearGradient(colors: [Color(hex: 0x1A1240), Color(hex: 0x0E1A2A)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color(hex: 0x3A2E7A)))
    }
}

struct FeaturesGrid: View {
    private struct Feature: Identifiable {
        let id: Int
        let title: String
        let desc: String
        let ready: Bool
    }

    private let features: [Feature] = [
        .init(id: 0, title: "اللعب عن بعد على PS5", desc: "بث مباشر عبر Wi‑Fi مع يد التحكم، ويوقظ الجهاز تلقائيًا.", ready: true),
        .init(id: 0, title: "العب من أي مكان عبر PSN", desc: "سجّل دخول PlayStation والعب من خارج البيت بدون إعداد الراوتر.", ready: true),
        .init(id: 0, title: "دخول PlayStation داخل التطبيق", desc: "رقم الحساب وأجهزتك تُجلب تلقائيًا بدون بحث.", ready: true),
        .init(id: 0, title: "الدردشة الصوتية", desc: "تكلّم مع رفاقك من مايك الآيفون أو السماعة.", ready: true),
        .init(id: 0, title: "كيبورد الآيفون للجهاز", desc: "اكتب البحث والرسائل وكلمات المرور من تلفونك.", ready: true),
        .init(id: 0, title: "ملف لكل لعبة", desc: "يعرف اللعبة ويرجّع إعداداتها تلقائيًا.", ready: true),
        .init(id: 0, title: "Siri والودجت", desc: "«يا Siri العب على NOVA Play» وزر إيقاظ في مركز التحكم.", ready: true),
        .init(id: 0, title: "العب على التلفزيون", desc: "كابل HDMI أو AirPlay، والآيفون يصير لوحة تحكم.", ready: true),
        .init(id: 0, title: "العب من خارج البيت", desc: "يتصل بجهازك عبر الإنترنت تلقائيًا بجودة مناسبة للـ 5G.", ready: true),
        .init(id: 0, title: "اهتزاز DualSense الدقيق", desc: "اهتزاز اللعبة الحقيقي لكل جهة من اليد، مع التحكم بالقوة.", ready: true),
        .init(id: 0, title: "الأزرار التكيفية L2/R2", desc: "مقاومة الزنادين كما صممتها اللعبة: قوس، فرامل، سلاح.", ready: true),
        .init(id: 1, title: "مسجّل اللحظات", desc: "آخر 15 ثانية محفوظة دائمًا، احفظها بلمسة.", ready: true),
        .init(id: 2, title: "مدير الشبكة", desc: "يعرض نوع الاتصال ويحذّرك قبل التقطيع.", ready: true),
        .init(id: 3, title: "حماية الحرارة والبطارية", desc: "يخفف المعالجة تلقائيًا إذا سخن الآيفون.", ready: true),
        .init(id: 4, title: "مؤشر تصويب مخصص", desc: "شكل ولون وحجم تختاره فوق أي لعبة.", ready: true),
        .init(id: 5, title: "حدة الصورة", desc: "تحسين الحواف والتفاصيل بعد الترقية.", ready: true),
        .init(id: 6, title: "إيقاظ الجهاز", desc: "يشغّل البلايستيشن من وضع الراحة من الآيفون.", ready: true),
        .init(id: 7, title: "تصحيح ألوان النظارة", desc: "يزيل الحواف الحمراء والزرقاء داخل عدسات XR.", ready: true),
        .init(id: 8, title: "ترجمة على النظارة", desc: "الترجمة العربية تظهر داخل النظارة مباشرة.", ready: true),
        .init(id: 9, title: "وضع الاستجابة الصفرية", desc: "تنبؤ بالإدخال وتعويض التأخير.", ready: false),
        .init(id: 10, title: "مساعد تكتيكي AI", desc: "تلميحات بالعربي عند الطلب.", ready: false),
        .init(id: 11, title: "أزرار لمسية مخصصة", desc: "تخطيطات قابلة للسحب مع اهتزاز دقيق.", ready: false),
        .init(id: 13, title: "دردشة صوتية مترجمة", desc: "تكلّم بالعربي ويسمعك صديقك بالإنجليزي.", ready: false),
        .init(id: 14, title: "مُبرز الأصوات", desc: "يكبّر صوت الخطوات ويبيّن اتجاهه.", ready: false),
        .init(id: 15, title: "مدرّب أداء AI", desc: "يحلل ردة فعلك بعد كل جولة.", ready: false),
        .init(id: 16, title: "وضع الحفلة", desc: "صديقك يتفرج أو يستلم اليد من جواله.", ready: false)
    ].enumerated().map { i, f in Feature(id: i + 1, title: f.title, desc: f.desc, ready: f.ready) }

    private let palette: [Color] = [Theme.cyan, Theme.lilac, Theme.mint, Theme.amber]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(features.count) ميزة للاعبين").font(.title3.bold())
                Spacer()
                Text("\(features.filter(\.ready).count) متاحة الآن").font(.caption).foregroundStyle(Theme.cyan)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(features) { f in
                    let color = palette[(f.id - 1) % palette.count]
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            IconTile(text: String(format: "%02d", f.id), color: color, size: 34, filled: false)
                            Spacer()
                            Text(f.ready ? "متاح" : "قريبًا")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(f.ready ? Theme.mint : Theme.muted)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background((f.ready ? Theme.mint : Theme.muted).opacity(0.12), in: Capsule())
                        }
                        Text(f.title).font(.subheadline.weight(.semibold))
                        Text(f.desc).font(.caption).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
                    .novaCard(radius: 18)
                }
            }
        }
    }
}
