import SwiftUI

struct RemoteBottomBar: View {
    @ObservedObject var model: RemoteSessionModel

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(GestureMode.allCases) { mode in
                    barButton(
                        title: mode.title,
                        selected: model.gestureMode == mode
                    ) {
                        model.setGestureMode(mode)
                    }
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))

            HStack(spacing: 2) {
                barButton(
                    title: "适应",
                    selected: model.zoomScale <= 1.001
                ) {
                    model.resetZoom()
                }
                barButton(
                    title: "150%",
                    selected: abs(model.zoomScale - 1.5) < 0.01
                ) {
                    model.setZoom(1.5)
                }
                barButton(
                    title: "200%",
                    selected: abs(model.zoomScale - 2.0) < 0.01
                ) {
                    model.setZoom(2.0)
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
        }
    }

    private func barButton(
        title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.92))
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(
                    selected ? Color.white.opacity(0.92) : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct RemoteRouteBadge: View {
    @ObservedObject var model: RemoteSessionModel

    var body: some View {
        if let route = model.connectionRoute {
            HStack(spacing: 6) {
                Circle()
                    .fill(route == .primary ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Image(systemName: route == .primary ? "link" : "wifi")
                    .font(.caption2.weight(.semibold))
                Text(route.title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
            .accessibilityLabel(Text(route == .primary ? "当前线路 USB" : "当前线路 Wi-Fi 备用"))
        }
    }
}

struct RemotePauseBanner: View {
    @ObservedObject var model: RemoteSessionModel

    var body: some View {
        if model.isInputPaused {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle.fill")
                Text("输入已暂停 · 请回电脑端「掌上遥控」恢复")
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.orange.opacity(0.7), lineWidth: 1)
            )
            .allowsHitTesting(false)
        }
    }
}

struct RemoteZoomHUDView: View {
    @ObservedObject var model: RemoteSessionModel

    var body: some View {
        if let text = model.zoomHUDText {
            Text(text)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.30), radius: 12, x: 0, y: 6)
                .allowsHitTesting(false)
        }
    }
}
