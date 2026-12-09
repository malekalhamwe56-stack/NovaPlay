import SwiftUI

/// الـ Hero ثلاثي الأبعاد: حلقات نيون تدور حول نواة متوهجة، وتتحرك مع إصبعك.
struct HeroView: View {
    var engineLabel: String
    var refreshRate: Int
    @State private var drag: CGSize = .zero

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Theme.cyan.opacity(0.28), Theme.violet.opacity(0.16), .clear],
                                         center: .center, startRadius: 0, endRadius: 170))
                    .frame(width: 340, height: 340)
                    .blur(radius: 6)

                ZStack {
                    ring(230, colors: [Theme.cyan, Theme.cyan.opacity(0.05), Theme.ice, Theme.cyan], width: 3)
                        .rotationEffect(.degrees(t * 40))
                        .rotation3DEffect(.degrees(68), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                    ring(188, colors: [Theme.violet, Theme.violet.opacity(0.05), Theme.lilac, Theme.violet], width: 3)
                        .rotationEffect(.degrees(-t * 55))
                        .rotation3DEffect(.degrees(62), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                    Circle()
                        .stroke(Theme.ice.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 7]))
                        .frame(width: 146, height: 146)
                        .rotationEffect(.degrees(t * 25))
                        .rotation3DEffect(.degrees(-50), axis: (x: 1, y: 0.6, z: 0), perspective: 0.5)
                    core
                }
                .rotation3DEffect(.degrees(sin(t * 0.9) * 14 + Double(drag.width) / 3),
                                  axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .rotation3DEffect(.degrees(cos(t * 0.7) * 6 - Double(drag.height) / 3),
                                  axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                .offset(y: sin(t * 1.1) * 8)

                badge(title: "معدل التحديث", value: "\(refreshRate) Hz", color: Theme.cyan)
                    .rotation3DEffect(.degrees(-14), axis: (x: 0, y: 1, z: 0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 30)
                badge(title: "محرّك AI", value: engineLabel, color: Theme.lilac)
                    .rotation3DEffect(.degrees(14), axis: (x: 0, y: 1, z: 0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.bottom, 26)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { drag = $0.translation }
                .onEnded { _ in withAnimation(.spring(response: 0.6, dampingFraction: 0.55)) { drag = .zero } }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("مجسم ثلاثي الأبعاد: \(engineLabel)، \(refreshRate) هيرتز")
    }

    private func ring(_ size: CGFloat, colors: [Color], width: CGFloat) -> some View {
        Circle()
            .stroke(AngularGradient(colors: colors, center: .center), lineWidth: width)
            .frame(width: size, height: size)
            .shadow(color: colors[0].opacity(0.8), radius: 12)
    }

    private var core: some View {
        Circle()
            .fill(RadialGradient(colors: [.white, Theme.cyan, Color(hex: 0x5B3BE0), Color(hex: 0x1A0F3D)],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 2, endRadius: 70))
            .frame(width: 92, height: 92)
            .shadow(color: Theme.cyan.opacity(0.7), radius: 30)
            .shadow(color: Theme.violet.opacity(0.5), radius: 60)
            .overlay(
                VStack(spacing: 0) {
                    Text("4K").font(.system(size: 24, weight: .heavy, design: .rounded))
                    Text("120 FPS").font(.system(size: 11, weight: .bold, design: .rounded))
                }
                .foregroundStyle(Theme.bg)
                .environment(\.layoutDirection, .leftToRight)
            )
    }

    private func badge(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(color)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(hex: 0x0D1117, alpha: 0.9), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.borderHi, lineWidth: 1))
    }
}
