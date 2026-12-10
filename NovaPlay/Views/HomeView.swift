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

    @ObservedObject private var consoles = PairedConsoles.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ConsoleCard(name: consoles.list.first?.nickname,
                            ps5: consoles.list.first?.ps5 ?? true,
                            network: system.network,
                            engineLabel: engineLabel,
                            refreshRate: system.maxFPS) {
                    showPicker = true
                }
                AIEngineCard()
                PortalSection {
                    NavigationLink { XRView() } label: {
                        PortalRow(icon: "eyeglasses", title: "العب على نظارة Beast XR",
                                  subtitle: "شاشة حتى 200 إنش وتصحيح الحواف الحمراء والزرقاء")
                    }
                    .buttonStyle(.plain)
                    NavigationLink { SettingsView() } label: {
                        PortalRow(icon: "slider.horizontal.3", title: "إعدادات الجودة")
                    }
                    .buttonStyle(.plain)
                }
                FeaturesGrid()
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("NOVA Play")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showPicker = true } label: { Label("ابدأ اللعب", systemImage: "play.fill") }
                    NavigationLink { SettingsView() } label: { Label("إعدادات الجودة", systemImage: "slider.horizontal.3") }
                    NavigationLink { XRView() } label: { Label("وضع نظارات XR", systemImage: "eyeglasses") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("المزيد")
            }
        }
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
}

/// بطاقة الجهاز الكبيرة: صورة، وتحتها شريط فيه شعار الجهاز واسمه ونقطة الحالة.
struct ConsoleCard: View {
    var name: String?
    var ps5: Bool
    var network: String
    var engineLabel: String
    var refreshRate: Int
    var onPlay: () -> Void

    var body: some View {
        Button(action: onPlay) {
            VStack(spacing: 0) {
                ZStack {
                    LinearGradient(colors: [Color(hex: 0x26262B), Color(hex: 0x121216)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "playstation.logo")
                        .font(.system(size: 64, weight: .regular))
                        .foregroundStyle(.white.opacity(0.14))
                    VStack {
                        HStack(spacing: 6) {
                            chip(engineLabel)
                            chip("\(refreshRate) Hz")
                            Spacer()
                        }
                        Spacer()
                        HStack {
                            Spacer()
                            Label("ابدأ اللعب", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 16).padding(.vertical, 9)
                                .background(Theme.brandGradient, in: Capsule())
                        }
                    }
                    .padding(14)
                }
                .aspectRatio(16 / 9, contentMode: .fit)

                HStack(spacing: 10) {
                    Image(systemName: "playstation.logo")
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40)
                        .background(Theme.cardHi, in: Circle())
                    Spacer()
                    HStack(spacing: 7) {
                        Text(name ?? (ps5 ? "PS5" : "PS4")).font(.body.weight(.medium)).foregroundStyle(Theme.text)
                        Circle().fill(name == nil ? Theme.muted : Theme.violet).frame(width: 8, height: 8)
                    }
                    Spacer()
                    Text(network)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.sub)
                        .frame(minWidth: 40, minHeight: 40)
                        .padding(.horizontal, 4)
                        .background(Theme.cardHi, in: Capsule())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .background(Theme.card)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("ابدأ اللعب على \(name ?? "الجهاز")")
    }

    private func chip(_ t: String) -> some View {
        Text(t)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.sub)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(.black.opacity(0.45), in: Capsule())
            .environment(\.layoutDirection, .leftToRight)
    }
}

struct AIEngineCard: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        PortalSection(header: "محرّك الذكاء الاصطناعي", footer: "كل المعالجة على الجهاز وبدون إنترنت.") {
            row("arrow.up.left.and.arrow.down.right", "ترقية الدقة بالذكاء الاصطناعي", "MetalFX حتى دقة الشاشة الكاملة", $settings.value.upscale)
            row("square.stack.3d.up", "توليد الفريمات", "60 ← 120 فريم · يضيف تأخيرًا بسيطًا", $settings.value.frameGen)
            row("character.bubble", "ترجمة فورية للعربية", "نصوص وحوارات اللعبة على الشاشة", $settings.value.translate)
            row("waveform", "دبلجة عربية", "صوت عربي للحوارات المترجمة", $settings.value.dub)
        }
    }

    private func row(_ icon: String, _ title: String, _ sub: String, _ binding: Binding<Bool>) -> some View {
        PortalRow(icon: icon, title: title, subtitle: sub) {
            Toggle("", isOn: binding).labelsHidden().tint(Theme.cyan)
        }
        .padding(.vertical, 4)
    }
}

struct FeaturesGrid: View {
    private struct Feature: Identifiable {
        let id: Int
        let title: String
        let desc: String
        let ready: Bool
    }

    // Plain tuples with an explicit type keep the type checker fast (a long list of .init(...) timed out).
    private static let rows: [(title: String, desc: String, ready: Bool)] = [
        ("اللعب عن بعد على PS5", "بث مباشر عبر Wi‑Fi مع يد التحكم، ويوقظ الجهاز تلقائيًا.", true),
        ("العب من أي مكان عبر PSN", "سجّل دخول PlayStation والعب من خارج البيت بدون إعداد الراوتر.", true),
        ("دخول PlayStation داخل التطبيق", "رقم الحساب وأجهزتك تُجلب تلقائيًا بدون بحث.", true),
        ("الدردشة الصوتية", "تكلّم مع رفاقك من مايك الآيفون أو السماعة.", true),
        ("كيبورد الآيفون للجهاز", "اكتب البحث والرسائل وكلمات المرور من تلفونك.", true),
        ("ملف لكل لعبة", "يعرف اللعبة ويرجّع إعداداتها تلقائيًا.", true),
        ("Siri والودجت", "«يا Siri العب على NOVA Play» وزر إيقاظ في مركز التحكم.", true),
        ("العب على التلفزيون", "كابل HDMI أو AirPlay، والآيفون يصير لوحة تحكم.", true),
        ("العب من خارج البيت", "يتصل بجهازك عبر الإنترنت تلقائيًا بجودة مناسبة للـ 5G.", true),
        ("اهتزاز DualSense الدقيق", "اهتزاز اللعبة الحقيقي لكل جهة من اليد، مع التحكم بالقوة.", true),
        ("الأزرار التكيفية L2/R2", "مقاومة الزنادين كما صممتها اللعبة: قوس، فرامل، سلاح.", true),
        ("مسجّل اللحظات", "آخر 15 ثانية محفوظة دائمًا، احفظها بلمسة.", true),
        ("مدير الشبكة", "يعرض نوع الاتصال ويحذّرك قبل التقطيع.", true),
        ("حماية الحرارة والبطارية", "يخفف المعالجة تلقائيًا إذا سخن الآيفون.", true),
        ("مؤشر تصويب مخصص", "شكل ولون وحجم تختاره فوق أي لعبة.", true),
        ("حدة الصورة", "تحسين الحواف والتفاصيل بعد الترقية.", true),
        ("إيقاظ الجهاز", "يشغّل البلايستيشن من وضع الراحة من الآيفون.", true),
        ("تصحيح ألوان النظارة", "يزيل الحواف الحمراء والزرقاء داخل عدسات XR.", true),
        ("ترجمة على النظارة", "الترجمة العربية تظهر داخل النظارة مباشرة.", true),
        ("وضع الاستجابة الصفرية", "تنبؤ بالإدخال وتعويض التأخير.", false),
        ("مساعد تكتيكي AI", "تلميحات بالعربي عند الطلب.", false),
        ("أزرار لمسية مخصصة", "تخطيطات قابلة للسحب مع اهتزاز دقيق.", false),
        ("دردشة صوتية مترجمة", "تكلّم بالعربي ويسمعك صديقك بالإنجليزي.", false),
        ("مُبرز الأصوات", "يكبّر صوت الخطوات ويبيّن اتجاهه.", false),
        ("مدرّب أداء AI", "يحلل ردة فعلك بعد كل جولة.", false),
        ("وضع الحفلة", "صديقك يتفرج أو يستلم اليد من جواله.", false)
    ]

    private let features: [Feature] = FeaturesGrid.rows.enumerated().map { i, f in
        Feature(id: i + 1, title: f.title, desc: f.desc, ready: f.ready)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PortalSection(header: "متاحة الآن · \(features.filter(\.ready).count)") {
                ForEach(features.filter(\.ready)) { f in
                    PortalRow(icon: "checkmark.circle", title: f.title, subtitle: f.desc) { EmptyView() }
                }
            }
            PortalSection(header: "قريبًا", footer: "\(features.count) ميزة للاعبين.") {
                ForEach(features.filter { !$0.ready }) { f in
                    PortalRow(icon: "clock", title: f.title, subtitle: f.desc, iconColor: Theme.muted) { EmptyView() }
                }
            }
        }
    }
}
