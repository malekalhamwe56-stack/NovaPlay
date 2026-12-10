import SwiftUI

struct DevicesView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var discovery: PS5Discovery
    @ObservedObject private var paired = PairedConsoles.shared
    @State private var host = ""
    @State private var pairingTarget: PS5Discovery.Console?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PSNAccountCard()

                if !paired.list.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("أجهزتي المربوطة").font(.headline)
                        ForEach(paired.list) { c in PairedRow(console: c) }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(paired.list.isEmpty ? "ربط البلايستيشن 5" : "ربط جهاز آخر").font(.headline)
                    HStack(spacing: 8) {
                        TextField("عنوان IP مثل 192.168.1.20", text: $host)
                            .keyboardType(.decimalPad)
                            .textInputAutocapitalization(.never)
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)
                            .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.borderHi))
                        Button {
                            discovery.probe(host: host)
                        } label: {
                            Group {
                                if discovery.searching { ProgressView().tint(Theme.bg) } else { Text("بحث").bold() }
                            }
                            .foregroundStyle(Theme.bg)
                            .frame(width: 80, height: 48)
                            .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    if let err = discovery.lastError {
                        Text(err).font(.caption).foregroundStyle(Theme.amber)
                    }
                    if let c = discovery.console {
                        HStack(spacing: 12) {
                            IconTile(text: c.ps5 ? "PS5" : "PS4", color: Theme.cyan, size: 40, filled: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.subheadline.weight(.semibold))
                                Text("\(c.host) · \(c.statusText)").font(.caption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if paired.paired(mac: c.mac) != nil {
                                Text("مربوط ✓")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.mint)
                            } else {
                                Button("ربط") { pairingTarget = c }
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Theme.bg)
                                    .frame(width: 70, height: 40)
                                    .background(Theme.mint, in: RoundedRectangle(cornerRadius: 12))
                                    .disabled(!c.awake)
                            }
                        }
                        .padding(12)
                        .novaCard(radius: 16)
                        if paired.paired(mac: c.mac) != nil {
                            Text("هذا الجهاز مربوط من قبل، وتم تحديث عنوانه إلى \(c.host). العب عليه من القائمة تحت.")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                        if !c.awake {
                            Text("شغّل الجهاز أولًا لإتمام الربط (بعد الربط يمكن إيقاظه من التطبيق).")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    Text("تجد العنوان في الجهاز: الإعدادات ← الشبكة ← عرض حالة الاتصال. وفعّل: الإعدادات ← النظام ← التشغيل عن بعد.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }

                DevicesList()
            }
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("الأجهزة")
        .onAppear { host = settings.value.ps5Host }
        .sheet(item: Binding(get: { pairingTarget.map { PairTarget(console: $0) } }, set: { pairingTarget = $0?.console })) { t in
            PairingView(console: t.console)
                .presentationDetents([.large])
        }
    }

    private struct PairTarget: Identifiable {
        let console: PS5Discovery.Console
        var id: String { console.host }
    }
}

private struct PairedRow: View {
    let console: PairedConsole
    @State private var waking = false
    @State private var editingRemote = false
    @State private var remoteText = ""

    var body: some View {
        HStack(spacing: 12) {
            IconTile(text: console.ps5 ? "PS5" : "PS4", color: Theme.mint, size: 40, filled: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(console.nickname.isEmpty ? "PlayStation" : console.nickname).font(.subheadline.weight(.semibold))
                if console.psnOnly {
                    Label("عبر حساب PlayStation · من أي مكان", systemImage: "network").font(.caption).foregroundStyle(Theme.cyan)
                } else {
                    Text(console.host).font(.caption).foregroundStyle(Theme.muted).environment(\.layoutDirection, .leftToRight)
                }
                if console.canUsePSN && !console.psnOnly {
                    Label("متاح عبر PSN من خارج البيت", systemImage: "network").font(.caption2).foregroundStyle(Theme.mint)
                }
                if let r = console.remoteHost {
                    Label(r, systemImage: "globe").font(.caption2).foregroundStyle(Theme.cyan)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            Spacer()
            if !console.psnOnly { Button {
                waking = true
                PS5Library.ensureInitialized()
                _ = console.host.withCString { h in console.registKey.withCString { k in nova_wakeup(h, k, console.ps5) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { waking = false }
            } label: {
                Image(systemName: waking ? "checkmark" : "power")
                    .frame(width: 44, height: 44)
                    .background(Theme.cardHi, in: Circle())
            }
            .accessibilityLabel("إيقاظ الجهاز") }
            Menu {
                if !console.psnOnly { Button {
                    remoteText = console.remoteHost ?? ""
                    editingRemote = true
                } label: { Label("العنوان الخارجي (اللعب من خارج البيت)", systemImage: "globe") } }
                Button("حذف الربط", role: .destructive) { PairedConsoles.shared.remove(console) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("خيارات")
        }
        .padding(12)
        .novaCard(radius: 16)
        .sheet(isPresented: $editingRemote) {
            RemoteHostView(console: console, text: $remoteText)
                .presentationDetents([.large])
        }
    }
}

/// إعداد اللعب من خارج البيت: عنوان IP عام أو اسم DDNS + شرح فتح المنافذ.
private struct RemoteHostView: View {
    let console: PairedConsole
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("مثل myps5.duckdns.org أو 85.12.34.56", text: $text)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                    Button {
                        let h = text.trimmingCharacters(in: .whitespaces)
                        guard !h.isEmpty else { return }
                        testing = true; result = nil
                        Task {
                            let c = await PS5Discovery.query(host: h, timeout: 3)
                            await MainActor.run {
                                testing = false
                                if let c { result = "✓ الجهاز يرد: \(c.name) · \(c.statusText)" }
                                else { result = "لا يوجد رد على منفذ 9302. هذا لا يمنع البث إن كانت منافذ 9295–9297 مفتوحة، لكن الإيقاظ عن بعد لن يعمل. جرّب الاختبار من بيانات الجوال لا من Wi‑Fi البيت." }
                            }
                        }
                    } label: {
                        HStack {
                            Text("اختبار الوصول")
                            if testing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    if let result { Text(result).font(.footnote) }
                } header: {
                    Text("العنوان الخارجي")
                } footer: {
                    Text("عند فشل العثور على الجهاز في الشبكة المحلية، يتصل التطبيق بهذا العنوان تلقائيًا بجودة الإنترنت المحددة في الإعدادات.")
                }

                Section("خطوات الإعداد مرة واحدة") {
                    Label("في الراوتر: ثبّت عنوان الجهاز المحلي \(console.host) (DHCP Reservation).", systemImage: "1.circle")
                    Label("افتح المنافذ (Port Forwarding) نحو \(console.host):\nTCP 9295 · UDP 9295 · UDP 9296 · UDP 9297 · UDP 9302", systemImage: "2.circle")
                    Label("إذا كان عنوان الإنترنت يتغير، فعّل DDNS في الراوتر (مثل DuckDNS أو No‑IP) واكتب الاسم هنا.", systemImage: "3.circle")
                    Label("على الجهاز: الإعدادات ← النظام ← توفير الطاقة ← الميزات المتاحة في وضع الراحة ← البقاء متصلًا بالإنترنت + التشغيل من الشبكة.", systemImage: "4.circle")
                    Label("إذا كان مزود الإنترنت يستخدم CGNAT (العنوان في الراوتر يبدأ بـ 100.64 أو مختلف عن عنوانك العام) فلن تعمل المنافذ؛ اطلب من المزود IP عامًا.", systemImage: "exclamationmark.triangle")
                }
                .font(.footnote)
            }
            .navigationTitle("اللعب من خارج البيت")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        PairedConsoles.shared.updateRemoteHost(console, remote: text)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// شاشة الربط: رمز الثمانية أرقام من الجهاز + رقم حساب PSN.
struct PairingView: View {
    let console: PS5Discovery.Console
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var accountID = PSNAccount.shared.accountIDBase64 ?? ""
    @State private var working = false
    @State private var showLogin = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("على الجهاز: الإعدادات ← النظام ← التشغيل عن بعد ← ربط جهاز. سيظهر رمز من 8 أرقام صالح لدقائق.")
                        .font(.footnote)
                    TextField("الرمز (8 أرقام)", text: $pin)
                        .keyboardType(.numberPad)
                        .environment(\.layoutDirection, .leftToRight)
                } header: {
                    Text("رمز الربط")
                }

                Section {
                    TextField("مثال: AbCdEfGh1234= أو رقم عشري", text: $accountID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                    if !PSNAccount.shared.isSignedIn {
                        Button {
                            showLogin = true
                        } label: {
                            Label("سجّل دخول PlayStation لتعبئته تلقائيًا", systemImage: "person.crop.circle.badge.checkmark")
                        }
                    }
                } header: {
                    Text("رقم حساب PSN")
                } footer: {
                    Text("هذا معرّف حسابك الرقمي (وليس اسم المستخدم). يمكنك الحصول عليه من تطبيق chiaki-ng على الكمبيوتر (يعرضه بعد تسجيل الدخول)، أو من أي أداة بحث عن «PSN Account ID». يُقبل بصيغة Base64 أو كرقم عشري. يُحفظ على جهازك فقط.")
                }

                if let error {
                    Section { Text(error).foregroundStyle(Theme.rose).font(.footnote) }
                }

                Section {
                    Button {
                        working = true
                        error = nil
                        PS5Pairing.pair(host: console.host, ps5: console.ps5, accountIDText: accountID, pinText: pin) { result in
                            working = false
                            switch result {
                            case .success(let c):
                                PairedConsoles.shared.add(c)
                                dismiss()
                            case .failure(let e):
                                error = e.localizedDescription
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if working { ProgressView() } else { Text("ربط الجهاز").bold() }
                            Spacer()
                        }
                    }
                    .disabled(working || pin.filter(\.isNumber).count != 8 || accountID.isEmpty)
                }
            }
            .navigationTitle("ربط \(console.name)")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showLogin) {
                PSNLoginView { accountID = PSNAccount.shared.accountIDBase64 ?? accountID }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
            }
        }
    }
}

/// قائمة الأجهزة المتصلة (تُستخدم في تبويب الأجهزة وفي وضع النظارة).
struct DevicesList: View {
    @EnvironmentObject var discovery: PS5Discovery
    @EnvironmentObject var system: SystemMonitor
    @ObservedObject private var link = PS5Link.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("الأجهزة المتصلة").font(.headline)
            VStack(spacing: 0) {
                if link.state == .streaming {
                    device("PS5", link.consoleName, "بث مباشر الآن", "متصل", Theme.mint, Theme.cyan)
                } else if let c = discovery.console {
                    device("PS5", c.name, "\(c.host) · \(c.type)", c.statusText, c.awake ? Theme.mint : Theme.amber, Theme.cyan)
                } else {
                    device("PS5", "PlayStation 5", "لم يتم البحث بعد", "—", Theme.muted, Theme.cyan)
                }
                if let d = system.externalDisplay {
                    device("XR", "نظارة XR / شاشة خارجية", "\(d.width)×\(d.height) · \(d.maxFPS)Hz", "متصلة", Theme.mint, Theme.lilac)
                } else {
                    device("XR", "نظارة Beast XR", "وصّلها بمنفذ USB‑C", "غير متصلة", Theme.muted, Theme.lilac)
                }
                if system.controllers.isEmpty {
                    device("PAD", "يد التحكم", "وصّلها بالبلوتوث من إعدادات الآيفون", "غير متصلة", Theme.muted, Theme.mint)
                } else {
                    ForEach(system.controllers, id: \.self) { name in
                        device("PAD", name, "بلوتوث", "متصلة", Theme.mint, Theme.mint)
                    }
                }
                device("EAR", system.audioRoute, "مخرج الصوت الحالي", "نشط", Theme.mint, Theme.amber)
                device("NET", "الشبكة", system.network, system.network == "Wi‑Fi" ? "ممتاز" : "تحقق", system.network == "Wi‑Fi" ? Theme.mint : Theme.amber, Theme.ice, last: true)
            }
            .padding(.horizontal, 14)
            .novaCard(radius: 20)
        }
    }

    private func device(_ code: String, _ name: String, _ info: String, _ status: String, _ statusColor: Color, _ tint: Color, last: Bool = false) -> some View {
        HStack(spacing: 12) {
            IconTile(text: code, color: tint, size: 40, filled: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(info).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(status).font(.caption).foregroundStyle(statusColor)
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.border).frame(height: 1) } }
    }
}

/// بطاقة حساب PlayStation: تسجيل الدخول، وجلب أجهزة الحساب للعب من أي مكان بدون إعداد الراوتر.
private struct PSNAccountCard: View {
    @ObservedObject private var psn = PSNAccount.shared
    @State private var showLogin = false
    @State private var loading = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                IconTile(text: "PSN", color: Theme.violet, size: 40, filled: psn.isSignedIn)
                VStack(alignment: .leading, spacing: 2) {
                    Text("حساب PlayStation Network").font(.subheadline.weight(.semibold))
                    Text(psn.needsRelogin ? "سجّل الدخول من جديد ليشتغل اللعب من أي مكان"
                         : psn.isSignedIn ? "مسجّل الدخول · اللعب من أي مكان متاح" : "سجّل الدخول للعب من أي مكان بدون إعداد الراوتر")
                        .font(.caption).foregroundStyle(psn.needsRelogin ? Color.orange : Theme.muted)
                }
                Spacer()
            }
            if psn.needsRelogin {
                Button {
                    psn.signOut()
                    showLogin = true
                } label: {
                    Text("تسجيل دخول جديد").bold().foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12))
                }
                Text("الدخول القديم بيجيب الأجهزة بس سوني بترفض فيه الاتصال عن بعد (403). الدخول الجديد بيصلّحها، ومرة وحدة بس.")
                    .font(.caption).foregroundStyle(Theme.muted)
            } else if psn.isSignedIn {
                HStack(spacing: 10) {
                    Button {
                        loading = true; message = nil
                        Task {
                            do {
                                let n = try await psn.refreshConsoles()
                                await MainActor.run { loading = false; message = n == 0 ? "لا توجد أجهزة على الحساب. فعّل التشغيل عن بعد على الجهاز." : "وُجد \(n) جهاز على حسابك" }
                            } catch {
                                await MainActor.run { loading = false; message = error.localizedDescription }
                            }
                        }
                    } label: {
                        HStack {
                            if loading { ProgressView().tint(Theme.bg) }
                            Text("جلب أجهزة الحساب").bold()
                        }
                            .foregroundStyle(Theme.bg).frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(loading)
                    Button("خروج", role: .destructive) { psn.signOut() }
                        .frame(width: 70, height: 44)
                        .background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 12))
                }
            } else {
                Button {
                    showLogin = true
                } label: {
                    Text("تسجيل الدخول").bold().foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(Theme.muted) }
        }
        .padding(14)
        .novaCard(radius: 18)
        .sheet(isPresented: $showLogin) {
            PSNLoginView { message = "تم تسجيل الدخول وجلب أجهزة الحساب" }
        }
    }
}
