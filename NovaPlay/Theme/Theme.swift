import SwiftUI

enum Theme {
    static let bg = Color(hex: 0x07080D)
    static let card = Color(hex: 0x0D1119)
    static let cardHi = Color(hex: 0x111722)
    static let border = Color(hex: 0x1A2132)
    static let borderHi = Color(hex: 0x23314A)
    static let cyan = Color(hex: 0x3DE1FF)
    static let ice = Color(hex: 0x9AF0FF)
    static let violet = Color(hex: 0x8B5CFF)
    static let lilac = Color(hex: 0xB9A4FF)
    static let mint = Color(hex: 0x5EE6A8)
    static let amber = Color(hex: 0xFFB45E)
    static let rose = Color(hex: 0xFF5E7A)
    static let text = Color(hex: 0xEEF2FF)
    static let sub = Color(hex: 0xA9B1C7)
    static let muted = Color(hex: 0x8C95AD)

    static let brandGradient = LinearGradient(colors: [cyan, Color(hex: 0x7A6BFF)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing)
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
    var radius: CGFloat = 22
    func body(content: Content) -> some View {
        content
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

extension View {
    func novaCard(radius: CGFloat = 22) -> some View { modifier(CardBackground(radius: radius)) }
}

struct IconTile: View {
    var text: String
    var color: Color
    var size: CGFloat = 40
    var filled = true
    var body: some View {
        Text(text)
            .font(.system(size: size * 0.32, weight: .bold, design: .rounded))
            .foregroundStyle(filled ? Theme.bg : color)
            .frame(width: size, height: size)
            .background(filled ? color : color.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}
