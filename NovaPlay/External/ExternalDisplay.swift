import SwiftUI
import UIKit

/// يُفعَّل تلقائيًا عند توصيل نظارة XR (أو أي شاشة) عبر USB‑C:
/// اللعبة تظهر على النظارة بدقتها الكاملة، والآيفون يصير لوحة تحكم.
final class ExternalSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let root = ExternalDisplayView()
            .environmentObject(AppSettings.shared)
            .environmentObject(StreamEngine.shared)
            .environment(\.layoutDirection, .rightToLeft)
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .black
        let w = UIWindow(windowScene: windowScene)
        w.rootViewController = host
        w.isHidden = false
        window = w

        let screen = windowScene.screen
        SystemMonitor.shared.externalDisplay = .init(width: Int(screen.nativeBounds.width),
                                                     height: Int(screen.nativeBounds.height),
                                                     maxFPS: screen.maximumFramesPerSecond)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil
        SystemMonitor.shared.externalDisplay = nil
        StreamEngine.shared.calibrationMode = false
    }
}

struct ExternalDisplayView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var engine: StreamEngine

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if engine.isRunning || engine.calibrationMode {
                MetalView(isExternal: true).ignoresSafeArea()
            } else {
                VStack(spacing: 14) {
                    Text("NOVA PLAY")
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.brandGradient)
                    Text(settings.value.externalMode == 1 ? "التلفزيون جاهز — ابدأ اللعب من الآيفون" : "النظارة جاهزة — ابدأ اللعب من الآيفون")
                        .font(.title3)
                        .foregroundStyle(Theme.sub)
                }
            }
            if engine.isRunning && settings.value.subtitlesOnGlasses && !engine.arabicLine.isEmpty {
                VStack {
                    Spacer()
                    Text(engine.arabicLine)
                        .font(.system(size: 34, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24).padding(.vertical, 12)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
                        .padding(.bottom, 60)
                        .frame(maxWidth: 1200)
                }
            }
        }
    }
}
