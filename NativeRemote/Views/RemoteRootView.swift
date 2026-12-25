import SwiftUI

struct RemoteRootView: View {
    @ObservedObject var model: RemoteSessionModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var isSettingsPresented = false
    @State private var isKeyboardPresented = false
    @State private var isTextInputPresented = false
    @State private var isToolsPresented = false
    @State private var didCheckInitialConfiguration = false

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VideoSurfaceView(displayLayer: model.pipeline.displayLayer)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .scaleEffect(model.zoomScale, anchor: .center)
                .offset(x: model.panOffset.width, y: model.panOffset.height)

            GestureCaptureView(
                videoSize: model.videoSize,
                input: model.inputQueue,
                mode: model.gestureMode,
                isEnabled: gestureInputEnabled,
                initialCursor: model.serverCursor,
                zoomScale: model.zoomScale,
                panOffset: model.panOffset,
                onViewportChange: { model.updateViewportSize($0) },
                onZoomChange: { model.setZoom($0) },
                onPanBy: { model.panBy(dx: $0.width, dy: $0.height) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()

            if model.isGamepadVisible {
                GamepadOverlayView(model: model)
            }

            statusOverlay
            RemoteZoomHUDView(model: model)

            if !model.isGamepadVisible {
                controlsOverlay
                bottomBarOverlay
            }

            pauseBannerOverlay
            toastOverlay

            if isKeyboardPresented {
                Color.black.opacity(0.26)
                    .ignoresSafeArea()
                    .onTapGesture {
                        isKeyboardPresented = false
                    }

                VStack {
                    Spacer()
                    ComputerKeyboardView(
                        model: model,
                        onClose: { isKeyboardPresented = false },
                        onOpenTextInput: {
                            isKeyboardPresented = false
                            isTextInputPresented = true
                        }
                    )
                }
            }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            model.activate()
            if !didCheckInitialConfiguration {
                didCheckInitialConfiguration = true
                if !model.isConfigured {
                    isSettingsPresented = true
                }
            }
        }
        .sheet(isPresented: $isSettingsPresented) {
            SettingsView(model: model)
                .interactiveDismissDisabled(!model.isConfigured)
        }
        .sheet(isPresented: $isToolsPresented) {
            ToolsPanelView(model: model, onOpenKeyboard: {
                isKeyboardPresented = true
            })
        }
        .sheet(isPresented: $isTextInputPresented) {
            TextInputSheet(model: model)
        }
        .onChange(of: isToolsPresented) { _, presented in
            if presented { isKeyboardPresented = false }
        }
        .onChange(of: isSettingsPresented) { _, presented in
            if presented { isKeyboardPresented = false }
        }
        .onChange(of: isTextInputPresented) { _, presented in
            if presented { isKeyboardPresented = false }
        }
        .onChange(of: model.canSendInput) { _, canSend in
            if !canSend { isKeyboardPresented = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                isKeyboardPresented = false
            }
        }
    }

    private var gestureInputEnabled: Bool {
        model.canSendInput
            && !isSettingsPresented
            && !isToolsPresented
            && !isKeyboardPresented
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch model.connectionState {
        case .streaming:
            EmptyView()

        case .idle:
            if !model.isConfigured {
                statusCard(
                    systemImage: "link.badge.plus",
                    title: "连接电脑",
                    message: "填写电脑服务器地址和配对令牌后即可开始。",
                    primaryTitle: "打开设置",
                    primaryAction: { isSettingsPresented = true }
                )
            }

        case .connecting:
            statusCard(
                systemImage: "wifi",
                title: "正在连接电脑…",
                message: model.server,
                showsProgress: true
            )

        case .receiving:
            statusCard(
                systemImage: "video",
                title: "已连接，等待画面…",
                message: "正在等待首个 H.264 关键帧与 SPS/PPS。",
                showsProgress: true
            )

        case .retrying(let message):
            statusCard(
                systemImage: "exclamationmark.triangle.fill",
                title: "连接中断，正在重试…",
                message: message,
                primaryTitle: "立即重试",
                primaryAction: { model.retryNow() },
                secondaryTitle: "设置",
                secondaryAction: { isSettingsPresented = true }
            )

        case .unauthorized(let message):
            statusCard(
                systemImage: "lock.fill",
                title: "配对失败",
                message: message,
                primaryTitle: "打开设置",
                primaryAction: { isSettingsPresented = true }
            )
        }
    }

    private func statusCard(
        systemImage: String,
        title: String,
        message: String,
        showsProgress: Bool = false,
        primaryTitle: String? = nil,
        primaryAction: (() -> Void)? = nil,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 13) {
            if showsProgress {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.15)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }

            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if primaryTitle != nil || secondaryTitle != nil {
                HStack(spacing: 12) {
                    if let secondaryTitle = secondaryTitle, let secondaryAction = secondaryAction {
                        Button(action: secondaryAction) {
                            Text(secondaryTitle)
                        }
                        .buttonStyle(.bordered)
                    }
                    if let primaryTitle = primaryTitle, let primaryAction = primaryAction {
                        Button(action: primaryAction) {
                            Text(primaryTitle)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: 430)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: 12)
        .padding(.horizontal, 24)
        .padding(.bottom, model.isGamepadVisible ? 50 : 0)
    }

    private var controlsOverlay: some View {
        VStack {
            HStack(alignment: .top) {
                RemoteRouteBadge(model: model)
                Spacer()
                HStack(spacing: 10) {
                    roundToolbarButton(
                        systemImage: "keyboard",
                        label: "键盘",
                        disabled: !model.canSendInput
                    ) {
                        isKeyboardPresented = true
                    }

                    roundToolbarButton(
                        systemImage: "ellipsis.circle.fill",
                        label: "工具",
                        disabled: !model.isConfigured
                    ) {
                        isToolsPresented = true
                    }

                    roundToolbarButton(
                        systemImage: "gearshape.fill",
                        label: "连接设置"
                    ) {
                        isSettingsPresented = true
                    }
                }
            }
            Spacer()
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
    }

    private func roundToolbarButton(
        systemImage: String,
        label: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
        .accessibilityLabel(label)
    }

    private var bottomBarOverlay: some View {
        VStack {
            Spacer()
            if model.isStreaming && !isKeyboardPresented {
                RemoteBottomBar(model: model)
                    .padding(.bottom, 10)
            }
        }
    }

    private var pauseBannerOverlay: some View {
        VStack {
            RemotePauseBanner(model: model)
                .padding(.top, model.isGamepadVisible ? 56 : 60)
            Spacer()
        }
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let message = model.transientMessage {
            VStack {
                Spacer()
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(
                        Color.black.opacity(0.76),
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                    )
                    .padding(.horizontal, 24)
                    .padding(.bottom, toastBottomPadding)
            }
            .allowsHitTesting(false)
        }
    }

    private var toastBottomPadding: CGFloat {
        if model.isGamepadVisible { return 26 }
        return model.isStreaming ? 70 : 26
    }
}
