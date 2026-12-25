import SwiftUI
import UIKit

private struct GamepadTapKey: Identifiable {
    var id: String { key }
    let title: String
    let key: String
}

private let gamepadTopKeys: [GamepadTapKey] = [
    GamepadTapKey(title: "Tab", key: "Tab"),
    GamepadTapKey(title: "Esc", key: "Escape"),
    GamepadTapKey(title: "Enter", key: "Enter"),
    GamepadTapKey(title: "1", key: "1"),
    GamepadTapKey(title: "2", key: "2"),
    GamepadTapKey(title: "3", key: "3")
]

struct GamepadOverlayView: View {
    @ObservedObject var model: RemoteSessionModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(gamepadTopKeys) { item in
                    Button {
                        _ = model.sendKey(item.key)
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(
                                Color.black.opacity(0.28),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .stroke(Color.white.opacity(0.28), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canSendInput)
                }

                Spacer()
                    .allowsHitTesting(false)

                Button {
                    model.setGamepadVisible(false)
                } label: {
                    Label("收起", systemImage: "xmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(Color.black.opacity(0.34), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.32), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 10)

            Spacer()
                .allowsHitTesting(false)

            HStack(alignment: .bottom) {
                GamepadJoystickView(model: model, radius: 78)
                Spacer()
                    .allowsHitTesting(false)
                GamepadActionPadView(model: model)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 16)
        .opacity(0.90)
    }
}

private struct GamepadJoystickView: View {
    @ObservedObject var model: RemoteSessionModel
    let radius: CGFloat

    @State private var knobOffset: CGSize = .zero

    private var knobRadius: CGFloat { radius * 0.36 }
    private var travelRadius: CGFloat { radius - knobRadius - 4 }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.26))
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.28), lineWidth: 2)
                )
                .allowsHitTesting(false)

            Circle()
                .fill(Color.white.opacity(0.20))
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.52), lineWidth: 1.5)
                )
                .frame(width: knobRadius * 2, height: knobRadius * 2)
                .offset(knobOffset)
                .allowsHitTesting(false)

            Text("WASD")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.55))
                .offset(y: radius - 15)
                .allowsHitTesting(false)

            // UIKit touch capture: only the circular joystick area intercepts
            // touches; the square corners pass through to GestureCaptureView.
            GamepadJoystickCaptureView(
                isEnabled: model.canSendInput,
                maxTravel: travelRadius,
                onMove: { offset in
                    knobOffset = offset
                    model.gamepadJoystick(
                        dx: offset.width / travelRadius,
                        dy: offset.height / travelRadius
                    )
                },
                onEnd: {
                    knobOffset = .zero
                    model.gamepadJoystickEnded()
                }
            )
            .frame(width: radius * 2, height: radius * 2)
        }
        .frame(width: radius * 2, height: radius * 2)
        .opacity(model.canSendInput ? 0.88 : 0.42)
        .onChange(of: model.canSendInput) { _, enabled in
            if !enabled {
                knobOffset = .zero
                model.gamepadJoystickEnded()
            }
        }
        .onDisappear {
            knobOffset = .zero
            model.gamepadJoystickEnded()
        }
    }
}

private struct GamepadJoystickCaptureView: UIViewRepresentable {
    let isEnabled: Bool
    let maxTravel: CGFloat
    let onMove: (CGSize) -> Void
    let onEnd: () -> Void

    func makeUIView(context: Context) -> GamepadJoystickUIView {
        let view = GamepadJoystickUIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isMultipleTouchEnabled = false
        view.isUserInteractionEnabled = isEnabled
        view.maxTravel = maxTravel
        view.onMove = onMove
        view.onEnd = onEnd
        return view
    }

    func updateUIView(_ uiView: GamepadJoystickUIView, context: Context) {
        uiView.maxTravel = maxTravel
        uiView.onMove = onMove
        uiView.onEnd = onEnd
        uiView.isUserInteractionEnabled = isEnabled
    }
}

private final class GamepadJoystickUIView: UIView {
    var maxTravel: CGFloat = 50
    var onMove: ((CGSize) -> Void)?
    var onEnd: (() -> Void)?

    private var activeTouch: UITouch?

    /// Restrict hit testing to the round joystick, not its bounding square.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = point.x - bounds.midX
        let dy = point.y - bounds.midY
        let radius = min(bounds.width, bounds.height) / 2
        return dx * dx + dy * dy <= radius * radius
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        report(touch)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        report(touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        endTouch()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        endTouch()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            endTouch()
        }
    }

    private func report(_ touch: UITouch) {
        let location = touch.location(in: self)
        var dx = location.x - bounds.midX
        var dy = location.y - bounds.midY
        let distance = (dx * dx + dy * dy).squareRoot()
        if distance > 0.001, distance > maxTravel {
            let scale = maxTravel / distance
            dx *= scale
            dy *= scale
        }
        onMove?(CGSize(width: dx, height: dy))
    }

    private func endTouch() {
        guard activeTouch != nil else { return }
        activeTouch = nil
        onEnd?()
    }
}

private struct GamepadActionPadView: View {
    @ObservedObject var model: RemoteSessionModel
    private let buttonDiameter: CGFloat = 62
    private let buttonOffset: CGFloat = 49

    var body: some View {
        ZStack {
            GamepadHoldButton(title: "Y", key: "R", diameter: buttonDiameter, model: model)
                .offset(y: -buttonOffset)
            GamepadHoldButton(title: "X", key: "F", diameter: buttonDiameter, model: model)
                .offset(x: -buttonOffset)
            GamepadHoldButton(title: "B", key: "E", diameter: buttonDiameter, model: model)
                .offset(x: buttonOffset)
            GamepadHoldButton(title: "A", key: "Space", diameter: buttonDiameter, model: model)
                .offset(y: buttonOffset)
        }
        .frame(width: 172, height: 172)
    }
}

private struct GamepadHoldButton: View {
    let title: String
    let key: String
    let diameter: CGFloat
    @ObservedObject var model: RemoteSessionModel

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.28))
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.40), lineWidth: 1.5)
                )
                .allowsHitTesting(false)

            Text(title)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.94))
                .allowsHitTesting(false)

            GamepadTouchCaptureView(
                isEnabled: model.canSendInput,
                onDown: { model.gamepadButtonDown(key) },
                onUp: { model.gamepadButtonUp(key) }
            )
        }
        .frame(width: diameter, height: diameter)
        .opacity(model.canSendInput ? 0.90 : 0.45)
    }
}

private struct GamepadTouchCaptureView: UIViewRepresentable {
    let isEnabled: Bool
    let onDown: () -> Void
    let onUp: () -> Void

    func makeUIView(context: Context) -> GamepadTouchUIView {
        let view = GamepadTouchUIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isMultipleTouchEnabled = true
        view.onDown = onDown
        view.onUp = onUp
        view.isUserInteractionEnabled = isEnabled
        return view
    }

    func updateUIView(_ uiView: GamepadTouchUIView, context: Context) {
        uiView.onDown = onDown
        uiView.onUp = onUp
        uiView.isUserInteractionEnabled = isEnabled
        if !isEnabled {
            uiView.releaseActiveTouches()
        }
    }
}

private final class GamepadTouchUIView: UIView {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    private var activeTouches = Set<UITouch>()

    /// Only the round button area intercepts touches; its square corners pass
    /// through to the gesture layer below.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = point.x - bounds.midX
        let dy = point.y - bounds.midY
        let radius = min(bounds.width, bounds.height) / 2
        return dx * dx + dy * dy <= radius * radius
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where !activeTouches.contains(touch) {
            activeTouches.insert(touch)
            onDown?()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if activeTouches.remove(touch) != nil {
                onUp?()
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if activeTouches.remove(touch) != nil {
                onUp?()
            }
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            releaseActiveTouches()
        }
    }

    func releaseActiveTouches() {
        let count = activeTouches.count
        guard count > 0 else { return }
        activeTouches.removeAll()
        for _ in 0..<count {
            onUp?()
        }
    }
}
