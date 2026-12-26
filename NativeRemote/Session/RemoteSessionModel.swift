import Foundation
import Combine
import CoreGraphics

/// App-level state machine that owns the video pipeline, the HTTP stream,
/// gestures, tools, zoom, audio and file-transfer support.
/// UI-facing members are updated on the main queue.
final class RemoteSessionModel: ObservableObject {
    enum ConnectionState: Equatable {
        case idle
        case connecting
        case receiving
        case streaming
        case retrying(String)
        case unauthorized(String)

        var isStreaming: Bool {
            if case .streaming = self { return true }
            return false
        }
    }

    enum ConnectionRoute: Equatable {
        case primary
        case fallback

        var title: String {
            switch self {
            case .primary: return "USB"
            case .fallback: return "Wi‑Fi 备用"
            }
        }
    }

    @Published private(set) var server: String
    @Published private(set) var fallbackServer: String
    @Published private(set) var pairToken: String
    @Published private(set) var connectionState: ConnectionState = .idle
    @Published private(set) var connectionRoute: ConnectionRoute?
    /// Dimensions of the video content. Header values are replaced by SPS
    /// dimensions as soon as the first format description has been parsed.
    @Published private(set) var videoSize: CGSize?
    /// Short non-blocking message (for example a failed input request).
    @Published private(set) var transientMessage: String?

    // MARK: Gesture / zoom state
    @Published private(set) var gestureMode: GestureMode
    @Published private(set) var videoQuality: VideoQuality
    @Published private(set) var zoomScale: CGFloat = 1
    @Published private(set) var panOffset: CGSize = .zero
    @Published private(set) var zoomHUDText: String?

    // MARK: PC control state
    @Published private(set) var isInputPaused = false
    @Published private(set) var inputPauseMessage: String?
    @Published private(set) var inputElevated = false
    @Published private(set) var inputElevating = false
    @Published private(set) var inputElevationError = ""
    @Published private(set) var serverCursor: CGPoint?

    // MARK: System audio state
    @Published private(set) var isAudioEnabled = false
    @Published private(set) var isAudioMuted = false
    @Published private(set) var audioStatusText = "未开启"
    @Published private(set) var gamepadAvailable = false
    @Published private(set) var isGamepadVisible = false

    let pipeline: H264VideoPipeline
    let inputQueue: InputQueue

    private let streamClient: H264StreamClient
    private let controlClient: RemoteControlClient
    private let audio: SystemAudioStreamer
    let fileService: FileTransferService
    private let defaults: UserDefaults

    private var primaryEndpoint: RemoteEndpoint?
    private var fallbackEndpoint: RemoteEndpoint?
    /// The endpoint currently driving video, input, status and audio.
    private var endpoint: RemoteEndpoint?

    private var isActive = false
    private var retryAttempt = 0
    private var retryWorkItem: DispatchWorkItem?
    private var firstFrameTimeoutWorkItem: DispatchWorkItem?
    private var transientClearWorkItem: DispatchWorkItem?
    private var zoomHUDWorkItem: DispatchWorkItem?
    private var statusPollWorkItem: DispatchWorkItem?
    private var statusPollGeneration: UInt64 = 0
    private var viewportSize: CGSize = .zero
    private var firstFrameTimeout: TimeInterval = 6.0
    private let statusPollInterval: TimeInterval = 2.5
    private var gamepadKeyPressCounts: [String: Int] = [:]
    private var gamepadJoystickHeld: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.pipeline = H264VideoPipeline()
        self.streamClient = H264StreamClient()
        self.inputQueue = InputQueue()
        self.controlClient = RemoteControlClient()
        self.audio = SystemAudioStreamer()
        self.fileService = FileTransferService()

        let savedServer = defaults.string(forKey: RemoteSettingsKeys.server) ?? RemoteSettings.defaultServer
        let savedFallback = defaults.string(forKey: RemoteSettingsKeys.fallbackServer) ?? RemoteSettings.defaultFallbackServer
        let savedToken = defaults.string(forKey: RemoteSettingsKeys.pairToken) ?? ""

        let normalized = RemoteSettings.normalized(server: savedServer, token: savedToken)
        let parsedPrimary = RemoteEndpoint(
            server: normalized.server,
            pairToken: normalized.pairToken
        )

        var parsedFallback: RemoteEndpoint?
        let trimmedFallback = savedFallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFallback.isEmpty, !normalized.pairToken.isEmpty {
            let normalizedFallback = RemoteSettings.normalized(
                server: trimmedFallback,
                token: normalized.pairToken
            )
            parsedFallback = RemoteEndpoint(
                server: normalizedFallback.server,
                pairToken: normalizedFallback.pairToken
            )
        }

        self.server = parsedPrimary == nil ? savedServer : normalized.server
        self.fallbackServer = parsedFallback?.baseURL.absoluteString ?? savedFallback
        self.pairToken = parsedPrimary == nil ? savedToken : normalized.pairToken
        self.primaryEndpoint = parsedPrimary
        self.fallbackEndpoint = parsedFallback
        self.endpoint = parsedPrimary
        self.connectionRoute = parsedPrimary == nil ? nil : .primary
        self.gestureMode = GestureMode(
            rawValue: defaults.string(forKey: GestureMode.storageKey) ?? ""
        ) ?? .scroll
        self.videoQuality = VideoQuality(
            rawValue: defaults.string(forKey: VideoQuality.storageKey) ?? ""
        ) ?? .standard
        self.gamepadAvailable = defaults.bool(forKey: RemoteSettingsKeys.gamepadAvailable)

        bindCallbacks()
    }

    deinit {
        retryWorkItem?.cancel()
        firstFrameTimeoutWorkItem?.cancel()
        transientClearWorkItem?.cancel()
        zoomHUDWorkItem?.cancel()
        statusPollWorkItem?.cancel()
        streamClient.stop()
    }

    var isConfigured: Bool { primaryEndpoint != nil }
    var isStreaming: Bool { connectionState.isStreaming }
    var canSendInput: Bool { isStreaming && !isInputPaused }

    /// The file server is expected on the same host as the active video
    /// endpoint, at port 8796, using the same pair token and plain HTTP.
    var fileServiceEndpoint: RemoteEndpoint? {
        guard let active = endpoint,
              var components = URLComponents(url: active.baseURL, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = "http"
        components.port = 8796
        guard let url = components.url else { return nil }
        return RemoteEndpoint(server: url.absoluteString, pairToken: active.pairToken)
    }

    private func bindCallbacks() {
        pipeline.onFormat = { [weak self] size in
            self?.handleVideoSize(size)
        }
        pipeline.onFirstFrame = { [weak self] in
            self?.handleFirstFrame()
        }
        pipeline.onFatalError = { [weak self] message in
            self?.handlePipelineFailure(message)
        }

        streamClient.onVideoInfo = { [weak self] width, height in
            self?.handleStreamInfo(width: width, height: height)
        }
        streamClient.onAccessUnit = { [weak self] accessUnit, isKeyframe in
            // Invoked on the stream client's parser queue. `pipeline.submit`
            // only captures the bytes and enqueues decoding; it does not read
            // any model state from this thread.
            self?.pipeline.submit(accessUnit: accessUnit, isKeyframe: isKeyframe)
        }
        streamClient.onFailure = { [weak self] message, isAuth in
            self?.handleStreamFailure(message, isAuth: isAuth)
        }

        inputQueue.onError = { [weak self] message in
            guard let self = self, self.isStreaming else { return }
            self.showTransient(message)
        }
        inputQueue.onUnauthorized = { [weak self] message in
            self?.handleInputUnauthorized(message)
        }
        inputQueue.onPaused = { [weak self] message in
            self?.handleInputPaused(message)
        }

        audio.onStatusChange = { [weak self] message in
            guard let self = self, self.isAudioEnabled else { return }
            self.audioStatusText = message
        }
        audio.onUnauthorized = { [weak self] message in
            self?.handleToolUnauthorized(message)
        }
    }

    // MARK: - Lifecycle

    func activate() {
        guard !isActive else { return }
        isActive = true
        if endpoint != nil {
            connectNow()
        } else {
            connectionState = .idle
        }
    }

    /// Stops video/audio promptly and makes a best-effort input release. The
    /// audio preference is kept; returning to foreground re-subscribes.
    func deactivate() {
        guard isActive else { return }
        isActive = false
        cancelRetry()
        cancelFirstFrameTimeout()
        stopStatusPolling()
        if isAudioEnabled {
            audio.stop()
            audioStatusText = "已暂停（后台）"
        }
        releaseAllGamepadKeys()
        inputQueue.releaseNow()
        streamClient.stop()
        pipeline.reset()
        connectionState = .idle
    }

    /// Validates and persists primary/fallback settings. Returns a
    /// user-presentable error, or nil on success.
    func saveSettings(
        server rawServer: String,
        token rawToken: String,
        fallbackServer rawFallbackServer: String
    ) -> String? {
        let normalized = RemoteSettings.normalized(server: rawServer, token: rawToken)
        guard !normalized.pairToken.isEmpty else {
            return "请填写配对令牌（pairToken，或粘贴带 ?k= 的配对链接）。"
        }
        guard let primary = RemoteEndpoint(
            server: normalized.server,
            pairToken: normalized.pairToken
        ) else {
            return "服务器地址无效。示例：http://192.168.137.1:8791"
        }

        let trimmedFallback = rawFallbackServer.trimmingCharacters(in: .whitespacesAndNewlines)
        var canonicalFallback = ""
        var newFallbackEndpoint: RemoteEndpoint?
        if !trimmedFallback.isEmpty {
            let normalizedFallback = RemoteSettings.normalized(
                server: trimmedFallback,
                token: primary.pairToken
            )
            guard let parsedFallback = RemoteEndpoint(
                server: normalizedFallback.server,
                pairToken: normalizedFallback.pairToken
            ) else {
                return "Wi‑Fi 备用地址无效。示例：http://192.168.1.108:8791"
            }
            newFallbackEndpoint = parsedFallback
            canonicalFallback = parsedFallback.baseURL.absoluteString
        }

        let canonicalServer = primary.baseURL.absoluteString
        defaults.set(canonicalServer, forKey: RemoteSettingsKeys.server)
        defaults.set(canonicalFallback, forKey: RemoteSettingsKeys.fallbackServer)
        defaults.set(primary.pairToken, forKey: RemoteSettingsKeys.pairToken)

        self.server = canonicalServer
        self.fallbackServer = canonicalFallback
        self.pairToken = primary.pairToken
        self.primaryEndpoint = primary
        self.fallbackEndpoint = newFallbackEndpoint
        self.endpoint = primary
        self.connectionRoute = .primary
        self.connectionState = .idle
        self.transientMessage = nil
        self.videoSize = nil
        self.retryAttempt = 0

        self.isInputPaused = false
        self.inputPauseMessage = nil
        self.inputElevated = false
        self.inputElevating = false
        self.inputElevationError = ""
        self.serverCursor = nil

        self.zoomScale = 1
        self.panOffset = .zero
        self.zoomHUDText = nil
        self.isGamepadVisible = false
        releaseAllGamepadKeys()

        audio.stop()
        audioStatusText = isAudioEnabled ? "连接中…" : "未开启"

        if isActive {
            connectNow()
        }
        return nil
    }

    func retryNow() {
        guard isActive, endpoint != nil else { return }
        retryAttempt = 0
        connectNow()
    }

    // MARK: - Settings helpers

    func setGestureMode(_ mode: GestureMode) {
        guard mode != gestureMode else { return }
        gestureMode = mode
        defaults.set(mode.rawValue, forKey: GestureMode.storageKey)
    }

    /// Persists the chosen H.264 profile and reopens the video stream through
    /// the normal connectNow restart path. Automatic retries and USB→Wi‑Fi
    /// fallback also call connectNow, so they always keep this quality.
    func setVideoQuality(_ quality: VideoQuality) {
        guard quality != videoQuality else { return }
        videoQuality = quality
        defaults.set(quality.rawValue, forKey: VideoQuality.storageKey)
        if isActive, endpoint != nil {
            retryAttempt = 0
            connectNow()
        }
    }

    // MARK: - Stream state machine

    private func connectNow() {
        cancelRetry()
        cancelFirstFrameTimeout()
        guard isActive, let endpoint = endpoint else { return }

        releaseAllGamepadKeys()
        // stop() is synchronous: after it returns, no callback from the old
        // H264StreamClient task can reach the pipeline. The queued reset then
        // runs before frames from the newly started task.
        streamClient.stop()
        pipeline.reset()
        inputQueue.configure(endpoint: endpoint)
        connectionState = .connecting
        streamClient.start(endpoint: endpoint, quality: videoQuality)
        scheduleFirstFrameTimeout()
        restartStatusPolling()

        if isAudioEnabled {
            audioStatusText = "连接中…"
            audio.start(endpoint: endpoint, muted: isAudioMuted)
        }
    }

    private func scheduleFirstFrameTimeout() {
        cancelFirstFrameTimeout()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.isActive else { return }
            self.firstFrameTimeoutWorkItem = nil
            switch self.connectionState {
            case .connecting, .receiving:
                break
            default:
                return
            }
            self.handlePipelineFailure(
                "已连接电脑，但 \(Int(self.firstFrameTimeout)) 秒内没有可显示的 H.264 画面，正在重试。"
            )
        }
        firstFrameTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + firstFrameTimeout,
            execute: item
        )
    }

    private func cancelFirstFrameTimeout() {
        firstFrameTimeoutWorkItem?.cancel()
        firstFrameTimeoutWorkItem = nil
    }

    private func scheduleRetry(message: String) {
        cancelRetry()
        cancelFirstFrameTimeout()
        guard isActive else { return }
        releaseAllGamepadKeys()

        retryAttempt += 1
        let delay: TimeInterval
        switch retryAttempt {
        case 1: delay = 0.5
        case 2: delay = 1.0
        case 3: delay = 2.0
        case 4: delay = 3.0
        default: delay = 5.0
        }

        connectionState = .retrying(message)
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.isActive else { return }
            guard case .retrying = self.connectionState else { return }
            self.retryWorkItem = nil
            self.connectNow()
        }
        retryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelRetry() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
    }

    private func handleStreamInfo(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        handleVideoSize(CGSize(width: width, height: height))
        if case .connecting = connectionState {
            connectionState = .receiving
        }
    }

    private func handleVideoSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if videoSize != size {
            videoSize = size
            panOffset = clampedPan(panOffset, zoom: zoomScale)
        }
    }

    private func handleFirstFrame() {
        guard isActive else { return }
        switch connectionState {
        case .connecting, .receiving:
            cancelFirstFrameTimeout()
            connectionState = .streaming
            retryAttempt = 0
        case .streaming:
            cancelFirstFrameTimeout()
        case .idle, .retrying, .unauthorized:
            // A late display callback from the previous stream generation must
            // not cancel an already scheduled reconnect or flip the UI back to
            // "streaming".
            return
        }
    }

    private func handleStreamFailure(_ message: String, isAuth: Bool) {
        guard isActive, isAwaitingVideoOrStreaming else { return }
        cancelFirstFrameTimeout()
        releaseAllGamepadKeys()
        streamClient.stop()
        pipeline.reset()

        if isAuth {
            inputQueue.configure(endpoint: nil)
            cancelRetry()
            stopStatusPolling()
            if isAudioEnabled {
                audio.stop()
                audioStatusText = "配对失败，音频已停止"
            }
            connectionState = .unauthorized(message)
        } else {
            inputQueue.releaseNow()
            // Primary (USB) is unreachable: fall back immediately to Wi‑Fi.
            if switchToFallbackIfAvailable() { return }
            scheduleRetry(message: message)
        }
    }

    private func handlePipelineFailure(_ message: String) {
        guard isActive, isAwaitingVideoOrStreaming else { return }
        cancelFirstFrameTimeout()
        releaseAllGamepadKeys()
        streamClient.stop()
        pipeline.reset()
        inputQueue.releaseNow()
        if switchToFallbackIfAvailable() { return }
        scheduleRetry(message: message)
    }

    private var isAwaitingVideoOrStreaming: Bool {
        switch connectionState {
        case .connecting, .receiving, .streaming:
            return true
        case .idle, .retrying, .unauthorized:
            return false
        }
    }

    private func switchToFallbackIfAvailable() -> Bool {
        guard connectionRoute == .primary,
              let fallback = fallbackEndpoint,
              let active = endpoint,
              active != fallback
        else { return false }

        endpoint = fallback
        connectionRoute = .fallback
        retryAttempt = 0
        showTransient("主地址连接失败，已自动切换到 Wi‑Fi 备用地址。", duration: 4.5)
        connectNow()
        return true
    }

    private func switchBackToPrimary() {
        guard connectionRoute == .fallback, let primary = primaryEndpoint else { return }
        endpoint = primary
        connectionRoute = .primary
        retryAttempt = 0
        showTransient("USB 主地址已恢复，已自动切回。", duration: 3.0)
        connectNow()
    }

    private func handleInputUnauthorized(_ message: String) {
        guard isActive else { return }
        cancelFirstFrameTimeout()
        releaseAllGamepadKeys()
        stopStatusPolling()
        streamClient.stop()
        pipeline.reset()
        inputQueue.configure(endpoint: nil)
        cancelRetry()
        if isAudioEnabled {
            audio.stop()
            audioStatusText = "配对失败，音频已停止"
        }
        connectionState = .unauthorized(message)
    }

    /// Public bridge for errors from file/control tools (401).
    func handleToolUnauthorized(_ message: String) {
        guard isActive else { return }
        handleInputUnauthorized(message)
    }

    // MARK: - Pause state

    private func handleInputPaused(_ message: String) {
        releaseAllGamepadKeys()
        isInputPaused = true
        inputPauseMessage = message
        showTransient(message, duration: 4.0)
    }

    func emergencyStop() {
        guard endpoint != nil else {
            showTransient("尚未连接电脑。")
            return
        }
        if isInputPaused {
            showTransient("输入已暂停；请回到电脑上的「掌上遥控」恢复。")
            return
        }
        inputQueue.emergencyStop()
        showTransient("正在发送紧急暂停…")
    }

    // MARK: - Keyboard / text

    @discardableResult
    func sendKey(_ key: String, modifiers: [String] = []) -> Bool {
        guard canSendInput else {
            showTransient(isInputPaused
                ? "输入已暂停；请回到电脑上的「掌上遥控」恢复。"
                : "尚未收到画面，请等待连接完成。")
            return false
        }
        inputQueue.sendKey(key, modifiers: modifiers)
        return true
    }

    @discardableResult
    func sendText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        guard canSendInput else {
            showTransient(isInputPaused
                ? "输入已暂停；请回到电脑上的「掌上遥控」恢复。"
                : "尚未收到画面，请等待连接完成。")
            return false
        }
        inputQueue.sendText(text)
        return true
    }

    // MARK: - Administrator elevation

    func requestElevation() {
        guard !inputElevated else {
            showTransient("管理员输入已启用。")
            return
        }
        guard !inputElevating else {
            showTransient("正在等待电脑上点 UAC「是」…")
            return
        }
        guard let endpoint = endpoint else {
            showTransient("尚未配置电脑地址。")
            return
        }

        inputElevating = true
        inputElevationError = ""
        showTransient("正在请求管理员输入，电脑上将弹出 UAC…")
        controlClient.requestElevation(endpoint: endpoint) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let value):
                if value.elevated {
                    self.inputElevated = true
                    self.inputElevating = false
                    self.inputElevationError = ""
                    self.showTransient("管理员输入已启用 · 可操作任务管理器等管理员窗口")
                } else if value.pending {
                    self.inputElevating = true
                    self.showTransient(
                        "电脑上将弹出 UAC，请在电脑上点「是」（手机无法操作 UAC）",
                        duration: 5.2
                    )
                } else {
                    self.inputElevating = false
                    self.showTransient("管理员输入请求未启动，请稍后重试。")
                }
            case .failure(.unauthorized(let message)):
                self.inputElevating = false
                self.handleToolUnauthorized(message)
            case .failure(.failed(let message)):
                self.inputElevating = false
                self.inputElevationError = message
                self.showTransient("无法请求管理员输入：\(message)", duration: 4.2)
            }
        }
    }

    // MARK: - Status polling / cursor / Wi‑Fi recovery

    private func restartStatusPolling() {
        statusPollGeneration &+= 1
        statusPollWorkItem?.cancel()
        statusPollWorkItem = nil
        guard isActive, endpoint != nil else { return }
        scheduleStatusPoll(after: 0, generation: statusPollGeneration)
    }

    private func stopStatusPolling() {
        statusPollGeneration &+= 1
        statusPollWorkItem?.cancel()
        statusPollWorkItem = nil
    }

    private func scheduleStatusPoll(after delay: TimeInterval, generation: UInt64) {
        guard isActive, generation == statusPollGeneration else { return }
        statusPollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.isActive, generation == self.statusPollGeneration else { return }
            self.statusPollWorkItem = nil
            self.pollStatusNow(generation: generation)
        }
        statusPollWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func pollStatusNow(generation: UInt64) {
        guard isActive, generation == statusPollGeneration, let endpoint = endpoint else { return }
        controlClient.fetchStatus(endpoint: endpoint, timeout: 2.5) { [weak self] result in
            guard let self = self, self.isActive, generation == self.statusPollGeneration else { return }
            self.applyStatusResult(result)
            guard generation == self.statusPollGeneration else { return }
            self.probePrimaryIfOnFallback(generation: generation)
        }
    }

    private func probePrimaryIfOnFallback(generation: UInt64) {
        guard connectionRoute == .fallback,
              let primary = primaryEndpoint,
              let active = endpoint,
              primary != active
        else {
            scheduleStatusPoll(after: statusPollInterval, generation: generation)
            return
        }

        controlClient.fetchStatus(endpoint: primary, timeout: 1.2) { [weak self] result in
            guard let self = self, self.isActive, generation == self.statusPollGeneration else { return }
            if case .success = result {
                self.switchBackToPrimary()
            } else {
                self.scheduleStatusPoll(after: self.statusPollInterval, generation: generation)
            }
        }
    }

    private func applyStatusResult(_ result: Result<RemoteStatusSnapshot, RemoteControlError>) {
        switch result {
        case .failure(.unauthorized(let message)):
            handleInputUnauthorized(message)
        case .failure:
            // Network errors are owned by the video/audio reconnect logic.
            return
        case .success(let status):
            let wasPaused = isInputPaused
            let wasElevated = inputElevated
            let wasElevating = inputElevating
            let oldElevationError = inputElevationError

            if status.paused {
                if !wasPaused {
                    handleInputPaused("电脑端已暂停操作，请回到电脑上的「掌上遥控」恢复。")
                    inputQueue.releaseNow()
                }
            } else if wasPaused {
                isInputPaused = false
                inputPauseMessage = nil
                showTransient("电脑端已恢复输入。")
            }

            inputElevated = status.inputElevated
            inputElevating = status.inputElevating
            inputElevationError = status.inputElevationError

            if status.inputElevated && !wasElevated {
                showTransient("管理员输入已启用 · 可操作任务管理器等管理员窗口")
            } else if !status.inputElevated,
                      !status.inputElevating,
                      !status.inputElevationError.isEmpty,
                      wasElevating || oldElevationError != status.inputElevationError {
                showTransient("管理员输入未启用：\(status.inputElevationError)")
            }

            serverCursor = status.cursor
        }
    }

    // MARK: - Zoom / local pan

    func updateViewportSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != viewportSize else { return }
        viewportSize = size
        let clamped = clampedPan(panOffset, zoom: zoomScale)
        if clamped != panOffset {
            panOffset = clamped
        }
    }

    func setZoom(_ value: CGFloat) {
        let clamped = min(3, max(1, value))
        zoomScale = clamped
        let nextPan = clampedPan(panOffset, zoom: clamped)
        if nextPan != panOffset {
            panOffset = nextPan
        }
        showZoomHUD(clamped)
    }

    func resetZoom() {
        zoomScale = 1
        panOffset = .zero
        showZoomHUD(1)
    }

    func panBy(dx: CGFloat, dy: CGFloat) {
        let proposed = CGSize(
            width: panOffset.width + dx,
            height: panOffset.height + dy
        )
        let clamped = clampedPan(proposed, zoom: zoomScale)
        if clamped != panOffset {
            panOffset = clamped
        }
    }

    private func clampedPan(_ proposed: CGSize, zoom: CGFloat) -> CGSize {
        guard let videoSize = videoSize,
              videoSize.width > 0, videoSize.height > 0,
              viewportSize.width > 0, viewportSize.height > 0
        else { return .zero }

        let fitScale = min(
            viewportSize.width / videoSize.width,
            viewportSize.height / videoSize.height
        )
        let scaledWidth = videoSize.width * fitScale * zoom
        let scaledHeight = videoSize.height * fitScale * zoom
        let maxX = max(0, (scaledWidth - viewportSize.width) / 2)
        let maxY = max(0, (scaledHeight - viewportSize.height) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }

    private func showZoomHUD(_ zoom: CGFloat) {
        let percent = Int((zoom * 100).rounded())
        zoomHUDText = percent <= 100 ? "适应 · 100%" : "\(percent)%"
        zoomHUDWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.zoomHUDText = nil
            self?.zoomHUDWorkItem = nil
        }
        zoomHUDWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: item)
    }

    // MARK: - System audio

    func setAudioEnabled(_ enabled: Bool) {
        guard enabled != isAudioEnabled else { return }
        isAudioEnabled = enabled
        if enabled {
            guard let endpoint = endpoint else {
                isAudioEnabled = false
                audioStatusText = "尚未连接电脑"
                showTransient("尚未配置电脑，无法播放系统声音。")
                return
            }
            audioStatusText = "连接中…"
            audio.start(endpoint: endpoint, muted: isAudioMuted)
        } else {
            isAudioMuted = false
            audio.setMuted(false)
            audio.stop()
            audioStatusText = "未开启"
        }
    }

    func setAudioMuted(_ muted: Bool) {
        guard isAudioEnabled else {
            isAudioMuted = false
            audio.setMuted(false)
            return
        }
        isAudioMuted = muted
        audio.setMuted(muted)
    }

    // MARK: - Virtual gamepad

    /// Persisted "show gamepad button" preference. Turning it off hides the
    /// layer and releases every gamepad key immediately.
    func setGamepadAvailable(_ available: Bool) {
        guard available != gamepadAvailable else { return }
        gamepadAvailable = available
        defaults.set(available, forKey: RemoteSettingsKeys.gamepadAvailable)
        if !available {
            isGamepadVisible = false
            releaseAllGamepadKeys()
        }
    }

    func setGamepadVisible(_ visible: Bool) {
        if visible {
            guard gamepadAvailable else { return }
            if !isGamepadVisible {
                isGamepadVisible = true
            }
        } else {
            isGamepadVisible = false
            releaseAllGamepadKeys()
        }
    }

    /// dx/dy are normalized joystick displacement (-1...1) from the center.
    /// Dead zone 0.28; opposite axes can hold two directions at once.
    func gamepadJoystick(dx: CGFloat, dy: CGFloat) {
        guard gamepadAvailable, isGamepadVisible, canSendInput else {
            if !gamepadJoystickHeld.isEmpty {
                for key in gamepadJoystickHeld {
                    gamepadReleaseKey(key)
                }
                gamepadJoystickHeld.removeAll()
            }
            return
        }

        var desired = Set<String>()
        if dy < -0.28 { desired.insert("W") }
        if dy > 0.28 { desired.insert("S") }
        if dx < -0.28 { desired.insert("A") }
        if dx > 0.28 { desired.insert("D") }

        let removed = gamepadJoystickHeld.subtracting(desired)
        let added = desired.subtracting(gamepadJoystickHeld)
        for key in removed {
            gamepadReleaseKey(key)
        }
        for key in added {
            gamepadPressKey(key)
        }
        gamepadJoystickHeld = desired
    }

    func gamepadJoystickEnded() {
        for key in gamepadJoystickHeld {
            gamepadReleaseKey(key)
        }
        gamepadJoystickHeld.removeAll()
    }

    func gamepadButtonDown(_ key: String) {
        guard gamepadAvailable, isGamepadVisible, canSendInput else { return }
        gamepadPressKey(key)
    }

    func gamepadButtonUp(_ key: String) {
        gamepadReleaseKey(key)
    }

    private func gamepadPressKey(_ key: String) {
        let nextCount = (gamepadKeyPressCounts[key] ?? 0) + 1
        gamepadKeyPressCounts[key] = nextCount
        if nextCount == 1 {
            inputQueue.keyDown(key)
        }
    }

    private func gamepadReleaseKey(_ key: String) {
        guard let count = gamepadKeyPressCounts[key], count > 0 else { return }
        if count <= 1 {
            gamepadKeyPressCounts.removeValue(forKey: key)
            inputQueue.keyUp(key)
        } else {
            gamepadKeyPressCounts[key] = count - 1
        }
    }

    /// Sends exactly one key-up per held key regardless of how many holders
    /// it had, and clears all local held-key bookkeeping.
    private func releaseAllGamepadKeys() {
        let keys = Array(gamepadKeyPressCounts.keys)
        gamepadKeyPressCounts.removeAll()
        gamepadJoystickHeld.removeAll()
        for key in keys {
            inputQueue.keyUp(key)
        }
    }

    // MARK: - Transient messages

    private func showTransient(_ message: String, duration: TimeInterval = 3.2) {
        transientMessage = message
        transientClearWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.transientMessage = nil
            self?.transientClearWorkItem = nil
        }
        transientClearWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }
}
