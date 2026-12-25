import Foundation

private struct InputAPIEnvelope: Decodable {
    let ok: Bool?
    let code: String?
    let message: String?
}

/// A single-flight `POST /api/input` sender.
///
/// - Requests are strictly serial, so down -> move -> up can never be
///   reordered by HTTP concurrency.
/// - Dragging keeps only the newest pending move (latest-point coalescing).
/// - Moves are paced below the server's ~80 requests/second token budget.
/// - `release` bypasses pacing and clears stale queued gestures.
final class InputQueue {
    /// Invoked on the main queue for non-authentication failures.
    var onError: ((String) -> Void)?
    /// Invoked on the main queue for HTTP 401.
    var onUnauthorized: ((String) -> Void)?
    /// Invoked on the main queue when the PC reports (or we trigger) an input pause.
    var onPaused: ((String) -> Void)?

    private struct Action {
        enum Kind: String {
            case tap
            case down
            case move
            case up
            case release
            case double
            case scroll
            case key
            case keyDown = "key-down"
            case keyUp = "key-up"
            case text
            case emergencyStop = "emergency-stop"
        }
        let kind: Kind
        let body: Data
    }

    private let queue = DispatchQueue(
        label: "com.dsh.phonecontrol.native.input-queue",
        qos: .userInteractive
    )
    private let session: URLSession

    private var endpoint: RemoteEndpoint?
    private var pending: [Action] = []
    private var inFlight = false
    private var generation: UInt64 = 0
    private var nextMoveAllowedAt: UInt64 = 0
    private var wakeScheduled = false
    private var lastErrorAt: UInt64 = 0

    /// ~55 moves/s leaves headroom under the server's 80 requests/s bucket.
    private let minimumMoveInterval: TimeInterval = 1.0 / 55.0

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3.0
        configuration.timeoutIntervalForResource = 7.0
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Public API (safe to call from the main thread)

    /// Installs a new endpoint and drops anything left from the old one.
    /// An in-flight request from the old generation is ignored when it returns.
    func configure(endpoint: RemoteEndpoint?) {
        // Synchronous so a new video generation cannot start while callbacks
        // from the previous input generation are still considered current.
        queue.sync {
            self.generation &+= 1
            self.endpoint = endpoint
            self.pending.removeAll()
            self.inFlight = false
            self.nextMoveAllowedAt = 0
            self.wakeScheduled = false
        }
    }

    func tap(x: Double, y: Double, button: String = "left") {
        queue.async { [weak self] in
            self?.enqueueLocked(kind: .tap, x: x, y: y, button: button)
        }
    }

    /// Right-click is represented by the server's `tap` action with button=right.
    func rightClick(x: Double, y: Double) {
        queue.async { [weak self] in
            self?.enqueueLocked(kind: .tap, x: x, y: y, button: "right")
        }
    }

    func doubleClick(x: Double, y: Double) {
        queue.async { [weak self] in
            self?.enqueueLocked(kind: .double, x: x, y: y, button: "left")
        }
    }

    /// Sends `down` at the original finger-down location once a drag starts.
    func beginDrag(x: Double, y: Double) {
        queue.async { [weak self] in
            self?.enqueueLocked(kind: .down, x: x, y: y)
        }
    }

    /// Coalesces with the previous queued move; never queued behind another
    /// move if that older point has not been sent yet.
    func dragMove(x: Double, y: Double) {
        queue.async { [weak self] in
            self?.enqueueLocked(kind: .move, x: x, y: y)
        }
    }

    /// Trackpad hover: an absolute mouse move at the client-tracked cursor.
    func hoverMove(x: Double, y: Double) {
        queue.async { [weak self] in
            self?.enqueueLocked(kind: .move, x: x, y: y, button: nil)
        }
    }

    /// Sends the final point as a `move`, then `up`, matching the web client.
    func endDrag(x: Double, y: Double) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.enqueueLocked(kind: .move, x: x, y: y)
            self.enqueueLocked(kind: .up, x: x, y: y)
        }
    }

    /// Scroll wheel at the current finger location. Server clamps to ±30 as well.
    func scroll(x: Double, y: Double, delta: Int) {
        let clampedDelta = min(30, max(-30, delta))
        guard clampedDelta != 0 else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let action = self.makeAction(
                kind: .scroll,
                x: x,
                y: y,
                button: nil,
                delta: clampedDelta
            ) else { return }
            self.appendActionLocked(action)
        }
    }

    /// Sends one VK-named key with optional lowercase modifiers.
    func sendKey(_ key: String, modifiers: [String] = []) {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }
        let allowed: Set<String> = ["ctrl", "alt", "shift", "win"]
        var seen = Set<String>()
        let normalizedModifiers = modifiers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { allowed.contains($0) && seen.insert($0).inserted }

        queue.async { [weak self] in
            guard let self = self else { return }
            guard let action = self.makeAction(
                kind: .key,
                key: normalizedKey,
                modifiers: normalizedModifiers
            ) else { return }
            self.appendActionLocked(action)
        }
    }

    /// Press-and-hold key used by the virtual gamepad.
    func keyDown(_ key: String) {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let action = self.makeAction(kind: .keyDown, key: normalizedKey) else { return }
            self.appendActionLocked(action)
        }
    }

    func keyUp(_ key: String) {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let action = self.makeAction(kind: .keyUp, key: normalizedKey) else { return }
            self.appendActionLocked(action)
        }
    }

    /// Sends `{"type":"text","text":...}` (newlines/Unicode preserved by JSONSerialization).
    func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        guard text.utf16.count <= 2000 else {
            queue.async { [weak self] in
                self?.reportErrorLocked("文本太长：电脑端一次最多接受 2000 个 UTF-16 字符。")
            }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let action = self.makeAction(kind: .text, text: text) else { return }
            self.appendActionLocked(action)
        }
    }

    /// Safety stop. Unlike gestures this drops queued work and orphans the
    /// currently in-flight request so it is sent immediately on its own.
    func emergencyStop() {
        queue.async { [weak self] in
            guard let self = self, self.endpoint != nil else { return }
            self.generation &+= 1
            self.pending.removeAll()
            self.inFlight = false
            self.nextMoveAllowedAt = 0
            self.wakeScheduled = false
            guard let action = self.makeAction(kind: .emergencyStop) else { return }
            self.pending.append(action)
            self.sendNextIfNeededLocked()
        }
    }

    /// Best-effort safety release: drops all queued gestures, orphans any
    /// in-flight input request, and asks the PC to release every held button/key
    /// immediately. `/api/input` handles `release` before pause/rate checks.
    func releaseNow() {
        queue.async { [weak self] in
            guard let self = self, self.endpoint != nil else { return }
            self.generation &+= 1
            self.pending.removeAll()
            self.inFlight = false
            self.nextMoveAllowedAt = 0
            self.wakeScheduled = false
            if let action = self.makeAction(kind: .release) {
                self.pending.append(action)
            }
            self.sendNextIfNeededLocked()
        }
    }

    // MARK: - State confined to `queue`

    private func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1.0, max(0.0, value))
    }

    private func makeAction(
        kind: Action.Kind,
        x: Double? = nil,
        y: Double? = nil,
        button: String? = nil,
        delta: Int? = nil,
        key: String? = nil,
        modifiers: [String]? = nil,
        text: String? = nil
    ) -> Action? {
        var payload: [String: Any] = ["type": kind.rawValue]
        if let x = x, let y = y {
            payload["x"] = clamp(x)
            payload["y"] = clamp(y)
            if let button = button {
                payload["button"] = button
            }
        }
        if let delta = delta {
            payload["delta"] = delta
        }
        if let key = key {
            payload["key"] = key
            if kind == .key {
                payload["modifiers"] = modifiers ?? []
            }
        }
        if let text = text {
            payload["text"] = text
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload, options: [])
        else { return nil }
        return Action(kind: kind, body: body)
    }

    private func enqueueLocked(
        kind: Action.Kind,
        x: Double? = nil,
        y: Double? = nil,
        button: String? = "left"
    ) {
        guard endpoint != nil, let action = makeAction(kind: kind, x: x, y: y, button: button) else { return }
        appendActionLocked(action)
    }

    private func appendActionLocked(_ action: Action) {
        if action.kind == .move, let last = pending.last, last.kind == .move {
            // Replace the not-yet-sent move. A move that is already in flight
            // cannot be recalled; this newer point will be sent right after it.
            pending[pending.count - 1] = action
        } else {
            pending.append(action)
        }
        sendNextIfNeededLocked()
    }

    private func sendNextIfNeededLocked() {
        guard !inFlight, let endpoint = endpoint, !pending.isEmpty else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        if pending[0].kind == .move, nextMoveAllowedAt > now {
            scheduleWakeLocked(
                after: Double(nextMoveAllowedAt - now) / 1_000_000_000
            )
            return
        }

        let action = pending.removeFirst()
        guard let request = endpoint.makeRequest(
            path: "/api/input",
            method: "POST",
            body: action.body,
            timeout: 3.0
        ) else {
            pending.removeAll()
            reportErrorLocked("服务器地址无效，无法发送触控操作。")
            return
        }

        inFlight = true
        if action.kind == .move {
            nextMoveAllowedAt = now &+ UInt64(minimumMoveInterval * 1_000_000_000)
        }

        let expectedGeneration = generation
        session.dataTask(with: request) { [weak self] data, response, error in
            self?.queue.async {
                self?.completeRequestLocked(
                    generation: expectedGeneration,
                    kind: action.kind,
                    data: data,
                    response: response,
                    error: error
                )
            }
        }.resume()
    }

    private func scheduleWakeLocked(after delay: TimeInterval) {
        guard !wakeScheduled else { return }
        wakeScheduled = true
        queue.asyncAfter(deadline: .now() + max(0, delay)) { [weak self] in
            guard let self = self else { return }
            self.wakeScheduled = false
            self.sendNextIfNeededLocked()
        }
    }

    private func completeRequestLocked(
        generation: UInt64,
        kind: Action.Kind,
        data: Data?,
        response: URLResponse?,
        error: Error?
    ) {
        // The endpoint changed while this request was in flight. Its result is
        // irrelevant and its completion must not clear the new queue's state.
        guard generation == self.generation else { return }
        inFlight = false

        if let error = error {
            let nsError = error as NSError
            if nsError.code != NSURLErrorCancelled {
                reportErrorLocked("触控操作没有送到电脑：\(error.localizedDescription)")
            }
            sendNextIfNeededLocked()
            return
        }

        guard let http = response as? HTTPURLResponse else {
            reportErrorLocked("电脑返回了无法识别的输入响应。")
            sendNextIfNeededLocked()
            return
        }

        let envelope = data.flatMap { try? JSONDecoder().decode(InputAPIEnvelope.self, from: $0) }
        let message = envelope?.message

        if http.statusCode == 401 {
            pending.removeAll()
            let text = message ?? "配对令牌无效或已过期，请重新设置 pairToken。"
            DispatchQueue.main.async { [weak self] in
                self?.onUnauthorized?(text)
            }
            return
        }

        if http.statusCode == 423 || envelope?.code == "paused" {
            // Input is paused on the PC. Drop the gesture, then ask the PC to
            // release held buttons; `release` is explicitly allowed while paused.
            pending.removeAll()
            if let action = makeAction(kind: .release) {
                pending.append(action)
                nextMoveAllowedAt = 0
            }
            notifyPausedLocked(message ?? "电脑端已暂停操作，请回到电脑上的「掌上遥控」恢复。")
            sendNextIfNeededLocked()
            return
        }

        if http.statusCode == 429 {
            // Back off briefly and keep the newest pending action(s) instead of
            // creating a retry storm.
            nextMoveAllowedAt = DispatchTime.now().uptimeNanoseconds &+ 200_000_000
            reportErrorLocked(message ?? "触控操作太快，已自动放慢。")
            scheduleWakeLocked(after: 0.20)
            return
        }

        if !(200..<300).contains(http.statusCode) || envelope?.ok != true {
            let fallback = data.flatMap { String(data: $0.prefix(512), encoding: .utf8) }
            reportErrorLocked(message ?? fallback ?? "触控操作失败（HTTP \(http.statusCode)）。")
        } else if kind == .emergencyStop {
            pending.removeAll()
            nextMoveAllowedAt = 0
            notifyPausedLocked("已暂停电脑端输入；请回到电脑上的「掌上遥控」恢复。")
        }

        sendNextIfNeededLocked()
    }

    private func notifyPausedLocked(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onPaused?(message)
        }
    }

    private func reportErrorLocked(_ message: String) {
        // A broken link can fail several queued requests almost simultaneously.
        // Rate-limit the toast so the user sees one clear message, not a storm.
        let now = DispatchTime.now().uptimeNanoseconds
        if lastErrorAt != 0, now &- lastErrorAt < 1_000_000_000 { return }
        lastErrorAt = now
        DispatchQueue.main.async { [weak self] in
            self?.onError?(message)
        }
    }
}
