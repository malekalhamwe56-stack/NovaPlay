import Foundation
import GameController

/// يقرأ يد التحكم المتصلة بالآيفون (DualSense أو أي يد بلوتوث) ويرسل حالتها للجهاز فورًا.
final class ControllerBridge {
    var send: ((_ buttons: UInt32, _ l2: UInt8, _ r2: UInt8, _ lx: Int16, _ ly: Int16, _ rx: Int16, _ ry: Int16) -> Void)?
    private var observers: [NSObjectProtocol] = []

    func start() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.attach(c) }
        })
        GCController.controllers().forEach(attach)
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        for c in GCController.controllers() { c.extendedGamepad?.valueChangedHandler = nil }
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        // زر PS والقوائم تذهب للجهاز لا للنظام
        pad.buttonHome?.preferredSystemGestureState = .disabled
        pad.buttonOptions?.preferredSystemGestureState = .disabled
        pad.buttonMenu.preferredSystemGestureState = .disabled
        pad.valueChangedHandler = { [weak self] gamepad, _ in self?.emit(gamepad) }
    }

    private func emit(_ p: GCExtendedGamepad) {
        var b: UInt32 = 0
        func set(_ on: Bool, _ bit: Int) { if on { b |= UInt32(bit) } }
        set(p.buttonA.isPressed, NOVA_BTN_CROSS)
        set(p.buttonB.isPressed, NOVA_BTN_CIRCLE)
        set(p.buttonX.isPressed, NOVA_BTN_SQUARE)
        set(p.buttonY.isPressed, NOVA_BTN_TRIANGLE)
        set(p.dpad.left.isPressed, NOVA_BTN_DPAD_LEFT)
        set(p.dpad.right.isPressed, NOVA_BTN_DPAD_RIGHT)
        set(p.dpad.up.isPressed, NOVA_BTN_DPAD_UP)
        set(p.dpad.down.isPressed, NOVA_BTN_DPAD_DOWN)
        set(p.leftShoulder.isPressed, NOVA_BTN_L1)
        set(p.rightShoulder.isPressed, NOVA_BTN_R1)
        set(p.leftThumbstickButton?.isPressed ?? false, NOVA_BTN_L3)
        set(p.rightThumbstickButton?.isPressed ?? false, NOVA_BTN_R3)
        set(p.buttonMenu.isPressed, NOVA_BTN_OPTIONS)
        set(p.buttonOptions?.isPressed ?? false, NOVA_BTN_SHARE)
        set(p.buttonHome?.isPressed ?? false, NOVA_BTN_PS)
        if let ds = p as? GCDualSenseGamepad { set(ds.touchpadButton.isPressed, NOVA_BTN_TOUCHPAD) }

        func axis(_ v: Float) -> Int16 { Int16(max(-1, min(1, v)) * 32767) }
        func trigger(_ v: Float) -> UInt8 { UInt8(max(0, min(1, v)) * 255) }
        send?(b,
              trigger(p.leftTrigger.value), trigger(p.rightTrigger.value),
              axis(p.leftThumbstick.xAxis.value), axis(-p.leftThumbstick.yAxis.value),
              axis(p.rightThumbstick.xAxis.value), axis(-p.rightThumbstick.yAxis.value))
    }
}
