import Foundation
import Combine
import CoreGraphics

/// App-level state machine that owns the video pipeline, the HTTP stream and
/// the serial input sender. UI-facing members are updated on the main queue.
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

    @Published private(set) var server: String
    @Published private(set) var pairToken: String
    @Published private(set) var connectionState: ConnectionState = .idle
    /// Dimensions of the video content. Header values are replaced by SPS
    /// dimensions as soon as the first format description has been parsed.
    @Published private(set) var videoSize: CGSize?
    /// Short non-blocking message (for example a failed input request).
    @Published private(set) var transientMessage: String?

    let pipeline: H264VideoPipeline
    let inputQueue: InputQueue

    private let streamClient: H264StreamClient
    private let defaults: UserDefaults
    private var endpoint: RemoteEndpoint?
    private var isActive = false
    private var retryAttempt = 0
    private var retryWorkItem: DispatchWorkItem?
    private var firstFrameTimeoutWorkItem: DispatchWorkItem?
    private var transientClearWorkItem: DispatchWorkItem?
    private var firstFrameTimeout: TimeInterval = 6.0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.pipeline = H264VideoPipeline()
        self.streamClient = H264StreamClient()
        self.inputQueue = InputQueue()

        let savedServer = defaults.string(forKey: RemoteSettingsKeys.server) ?? RemoteSettings.defaultServer
        let savedToken = defaults.string(forKey: RemoteSettingsKeys.pairToken) ?? ""
        let normalized = RemoteSettings.normalized(server: savedServer, token: savedToken)
        let parsedEndpoint = RemoteEndpoint(
            server: normalized.server,
            pairToken: normalized.pairToken
        )
        self.server = parsedEndpoint == nil ? savedServer : normalized.server
        self.pairToken = parsedEndpoint == nil ? savedToken : normalized.pairToken
        self.endpoint = parsedEndpoint

        bindCallbacks()
    }

    deinit {
        retryWorkItem?.cancel()
        firstFrameTimeoutWorkItem?.cancel()
        transientClearWorkItem?.cancel()
        streamClient.stop()
    }

    var isConfigured: Bool { endpoint != nil }
    var isStreaming: Bool { connectionState.isStreaming }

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
    }

    // MARK: - Lifecycle

    /// Called when the scene becomes active (and from the root view's onAppear).
    func activate() {
        guard !isActive else { return }
        isActive = true
        if endpoint != nil {
            connectNow()
        } else {
            connectionState = .idle
        }
    }

    /// Called when the scene enters the background. Stops video promptly and
    /// makes a best-effort `release` request so no mouse button stays held.
    func deactivate() {
        guard isActive else { return }
        isActive = false
        cancelRetry()
        cancelFirstFrameTimeout()
        inputQueue.releaseNow()
        streamClient.stop()
        pipeline.reset()
        connectionState = .idle
    }

    /// Validates and persists settings. Returns a user-presentable error, or
    /// nil on success. Reconnects immediately when the app is active.
    func saveSettings(server rawServer: String, token rawToken: String) -> String? {
        let normalized = RemoteSettings.normalized(server: rawServer, token: rawToken)
        guard !normalized.pairToken.isEmpty else {
            return "请填写配对令牌（pairToken，或粘贴带 ?k= 的配对链接）。"
        }
        guard let endpoint = RemoteEndpoint(
            server: normalized.server,
            pairToken: normalized.pairToken
        ) else {
            return "服务器地址无效。示例：http://192.168.137.1:8791"
        }

        let canonicalServer = endpoint.baseURL.absoluteString
        defaults.set(canonicalServer, forKey: RemoteSettingsKeys.server)
        defaults.set(endpoint.pairToken, forKey: RemoteSettingsKeys.pairToken)

        self.server = canonicalServer
        self.pairToken = endpoint.pairToken
        self.endpoint = endpoint
        self.connectionState = .idle
        self.transientMessage = nil
        self.videoSize = nil
        self.retryAttempt = 0

        if isActive {
            connectNow()
        }
        return nil
    }

    /// User-initiated immediate retry (for example the "立即重试" button).
    func retryNow() {
        guard isActive, endpoint != nil else { return }
        retryAttempt = 0
        connectNow()
    }

    // MARK: - Stream state machine

    private func connectNow() {
        cancelRetry()
        cancelFirstFrameTimeout()
        guard isActive, let endpoint = endpoint else { return }

        // stop() is synchronous: after it returns, no callback from the old
        // H264StreamClient task can reach the pipeline. The queued reset then
        // runs before frames from the newly started task.
        streamClient.stop()
        pipeline.reset()
        inputQueue.configure(endpoint: endpoint)
        connectionState = .connecting
        streamClient.start(endpoint: endpoint)
        scheduleFirstFrameTimeout()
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
        streamClient.stop()
        pipeline.reset()

        if isAuth {
            inputQueue.configure(endpoint: nil)
            cancelRetry()
            connectionState = .unauthorized(message)
        } else {
            // If this happened mid-drag, at least try to lift the mouse button.
            // The PC also auto-releases a stale drag after 3.5 seconds.
            inputQueue.releaseNow()
            scheduleRetry(message: message)
        }
    }

    private func handlePipelineFailure(_ message: String) {
        guard isActive, isAwaitingVideoOrStreaming else { return }
        cancelFirstFrameTimeout()
        streamClient.stop()
        pipeline.reset()
        inputQueue.releaseNow()
        scheduleRetry(message: message)
    }

    /// True only while the current generation may still produce a failure
    /// callback. This drops late callbacks after a retry has been scheduled.
    private var isAwaitingVideoOrStreaming: Bool {
        switch connectionState {
        case .connecting, .receiving, .streaming:
            return true
        case .idle, .retrying, .unauthorized:
            return false
        }
    }

    private func handleInputUnauthorized(_ message: String) {
        guard isActive else { return }
        cancelFirstFrameTimeout()
        streamClient.stop()
        pipeline.reset()
        inputQueue.configure(endpoint: nil)
        cancelRetry()
        connectionState = .unauthorized(message)
    }

    // MARK: - Transient messages

    private func showTransient(_ message: String) {
        transientMessage = message
        transientClearWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.transientMessage = nil
            self?.transientClearWorkItem = nil
        }
        transientClearWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: item)
    }
}
