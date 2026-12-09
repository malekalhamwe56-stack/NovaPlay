import SwiftUI
import MetalKit

/// عرض Metal يعمل بـ 120 فريم على شاشة ProMotion.
struct MetalView: UIViewRepresentable {
    var isExternal = false

    final class Coordinator {
        let renderer: Renderer?
        init(isExternal: Bool) {
            renderer = Renderer(isExternal: isExternal)
            if let renderer { StreamEngine.shared.attach(renderer) }
        }
        deinit {
            if let renderer { StreamEngine.shared.detach(renderer) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(isExternal: isExternal) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.renderer?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false          // لازم حتى نكتب من compute shader
        view.preferredFramesPerSecond = 120
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.backgroundColor = .black
        view.delegate = context.coordinator.renderer
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
