import SwiftUI

/// ثيم داكن بأسلوب iOS 26: خلفية سوداء صافية، مجموعات رمادية بزوايا كبيرة، أيقونات ومفاتيح سماوية،
/// وشريط سفلي زجاجي (Liquid Glass) من النظام.
enum Theme {
    static let bg = Color.black
    static let card = Color(hex: 0x1C1C1E)        // خلفية المجموعة
    static let cardHi = Color(hex: 0x2C2C2E)      // أزرار داخل المجموعات
    static let border = Color.clear               // بدون حدود
    static let borderHi = Color.white.opacity(0.07)
    static let separator = Color.white.opacity(0.12)

    static let cyan = Color(hex: 0x4CC8F4)        // اللون الأساسي: المفاتيح والأيقونات والروابط
    static let ice = Color(hex: 0x98989F)
    static let violet = Color(hex: 0xBF5AF2)      // نقطة «متصل»
    static let lilac = Color(hex: 0xAEAEB2)
    static let mint = Color(hex: 0x30D158)
    static let amber = Color(hex: 0xF2C744)
    static let rose = Color(hex: 0xFF453A)
    static let text = Color.white
    static let sub = Color(hex: 0x98989F)
    static let muted = Color(hex: 0x8D8D93)

    /// الأزرار الأساسية: فاتحة بنص أسود.
    static let brandGradient = LinearGradient(colors: [Color(hex: 0xE5E5EA), Color(hex: 0xE5E5EA)],
                                              startPoint: .top, endPoint: .bottom)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

struct CardBackground: ViewModifier {
    var radius: CGFloat = 26
    func body(content: Content) -> some View {
        content
            .background(Theme.card, in: RoundedRectangle(cornerRadius: max(radius, 22), style: .continuous))
    }
}

extension View {
    func novaCard(radius: CGFloat = 26) -> some View { modifier(CardBackground(radius: radius)) }
}

/// أيقونة صغيرة بدون مربع ملوّن (رمز نصي بلون خافت).
struct IconTile: View {
    var text: String
    var color: Color
    var size: CGFloat = 40
    var filled = true
    var body: some View {
        Text(text)
            .font(.system(size: size * 0.34, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: size, height: size)
    }
}

/// مجموعة بأسلوب الإعدادات: عنوان صغير رمادي، صفوف بفواصل، وشرح تحتها.
struct PortalSection<Content: View>: View {
    var header: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header {
                Text(header)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.sub)
                    .padding(.horizontal, 20)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.offset) { i, view in
                        view
                        if i < subviews.count - 1 {
                            Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.leading, 56)
                        }
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// صف بأيقونة سماوية وعنوان وقيمة/سهم.
struct PortalRow<Accessory: View>: View {
    var icon: String
    var title: String
    var subtitle: String? = nil
    var iconColor: Color = Theme.cyan
    var titleColor: Color = Theme.text
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(iconColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }
}

extension PortalRow where Accessory == PortalChevron {
    init(icon: String, title: String, subtitle: String? = nil, iconColor: Color = Theme.cyan, titleColor: Color = Theme.text) {
        self.init(icon: icon, title: title, subtitle: subtitle, iconColor: iconColor, titleColor: titleColor) { PortalChevron() }
    }
}

struct PortalChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(hex: 0x5A5A5E))
    }
}
