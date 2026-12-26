import Foundation

private struct StreamServerErrorBody: Decodable {
    let ok: Bool?
    let message: String?
    let code: String?
}

/// Reads the PC's long-lived `GET /api/h264?q=<quality>` response and turns the
/// length-prefixed Annex-B wire format into access units for the decoder.
///
/// All mutable state is confined to `queue`. The URLSession delegate queue uses
/// the same serial queue as its underlying queue, so `start`/`stop` can safely
/// cut off callback delivery before the next stream generation starts.
final class H264StreamClient: NSObject, URLSessionDataDelegate {
    /// (width, height) from the x-video-* response headers. The SPS dimensions
    /// delivered by the decoder are authoritative and will replace these.
    var onVideoInfo: ((Int, Int) -> Void)?
    /// (Annex-B access unit, flags bit 0 = keyframe). Invoked on `queue`.
    var onAccessUnit: ((Data, Bool) -> Void)?
    /// (message, isAuthenticationFailure). Invoked on the main queue.
    var onFailure: ((String, Bool) -> Void)?

    private let queue = DispatchQueue(
        label: "com.dsh.phonecontrol.native.h264-stream",
        qos: .userInitiated
    )
    private var operations: OperationQueue!
    private var session: URLSession?
    private var task: URLSessionDataTask?

    private var isActive = false
    private var endpoint: RemoteEndpoint?
    private var httpStatus: Int?
    private var buffer = Data()
    private var bufferOffset = 0
    private var errorBody = Data()
    private var watchdog: DispatchSourceTimer?
    private var startedAt: UInt64 = 0
    private var lastPacketAt: UInt64 = 0

    private let packetHeaderSize = 5
    private let maxPacketLength = 8 * 1024 * 1024
    private let secondsWithoutFramesBeforeReconnect: TimeInterval = 6.0
    private let secondsWithoutResponseBeforeReconnect: TimeInterval = 8.0

    override init() {
        super.init()
        let queue = OperationQueue()
        queue.name = "NativeRemote.H264StreamClient.delegate"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        // URLSession delivers delegate callbacks through this OperationQueue.
        // Giving it our serial dispatch queue lets start()/stop() run as
        // barriers without ever touching URLSession state from two threads.
        queue.underlyingQueue = self.queue
        self.operations = queue
    }

    /// Synchronously replaces any previous stream. Call from a thread other
    /// than `queue` (the model calls it from the main thread).
    func start(endpoint: RemoteEndpoint, quality: VideoQuality) {
        queue.sync {
            self.stopLocked()
            self.beginLocked(endpoint: endpoint, quality: quality)
        }
    }

    /// Synchronously stops the stream. No `onFailure` is emitted for an
    /// intentional stop, and no callback for the old task can arrive after
    /// this method returns.
    func stop() {
        queue.sync {
            self.stopLocked()
        }
    }

    // MARK: - State confined to `queue`

    private func beginLocked(endpoint: RemoteEndpoint, quality: VideoQuality) {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        guard var request = endpoint.makeRequest(
            path: "/api/h264",
            queryItems: [
                URLQueryItem(name: "q", value: quality.rawValue),
                URLQueryItem(name: "t", value: timestamp)
            ],
            timeout: 3600
        ) else {
            reportFailureLocked("服务器地址无效，无法建立视频请求。", isAuth: false)
            return
        }
        request.setValue("1", forHTTPHeaderField: "x-phone-control-native")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.networkServiceType = .video

        let configuration = URLSessionConfiguration.ephemeral
        // A read timeout only fires when bytes stop arriving. Video frames
        // normally arrive continuously; the explicit watchdog below gives a
        // much shorter recovery time than waiting for this timeout.
        configuration.timeoutIntervalForRequest = 15
        // Do not put a short overall limit on a stream that is designed to
        // stay open indefinitely. The watchdog owns no-frame recovery.
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpShouldUsePipelining = false
        configuration.httpMaximumConnectionsPerHost = 1

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)
        let task = session.dataTask(with: request)
        task.priority = 1.0

        self.endpoint = endpoint
        self.session = session
        self.task = task
        self.isActive = true
        self.httpStatus = nil
        self.buffer = Data()
        self.bufferOffset = 0
        self.errorBody = Data()
        self.startedAt = DispatchTime.now().uptimeNanoseconds
        self.lastPacketAt = self.startedAt

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + 1.0,
            repeating: .seconds(1),
            leeway: .milliseconds(200)
        )
        timer.setEventHandler { [weak self] in
            self?.watchdogFiredLocked()
        }
        self.watchdog = timer
        timer.resume()

        task.resume()
    }

    private func stopLocked() {
        isActive = false
        watchdog?.setEventHandler {}
        watchdog?.cancel()
        watchdog = nil
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        endpoint = nil
        httpStatus = nil
        buffer = Data()
        bufferOffset = 0
        errorBody = Data()
    }

    private func reportFailureLocked(_ message: String, isAuth: Bool) {
        // `stopLocked` clears active state before the async hop, so duplicate
        // callbacks cannot arrive from the same task.
        stopLocked()
        DispatchQueue.main.async { [weak self] in
            self?.onFailure?(message, isAuth)
        }
    }

    private func watchdogFiredLocked() {
        guard isActive else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if httpStatus == 200 {
            let elapsed = Double(now &- lastPacketAt) / 1_000_000_000
            if elapsed > secondsWithoutFramesBeforeReconnect {
                reportFailureLocked(
                    "超过 \(Int(secondsWithoutFramesBeforeReconnect)) 秒没有收到视频帧，正在重新连接。",
                    isAuth: false
                )
            }
        } else {
            let elapsed = Double(now &- startedAt) / 1_000_000_000
            if elapsed > secondsWithoutResponseBeforeReconnect {
                reportFailureLocked(
                    "连接电脑后等待视频响应超时，请检查服务器地址和网络。",
                    isAuth: false
                )
            }
        }
    }

    private func parseBufferLocked() {
        while isActive {
            let available = buffer.count - bufferOffset
            guard available >= packetHeaderSize else { break }

            let header = buffer.startIndex + bufferOffset
            let length =
                (Int(buffer[header]) << 24) |
                (Int(buffer[header + 1]) << 16) |
                (Int(buffer[header + 2]) << 8) |
                Int(buffer[header + 3])

            guard length > 0, length <= maxPacketLength else {
                reportFailureLocked(
                    "H.264 帧长度无效（\(length) 字节），正在重新连接。",
                    isAuth: false
                )
                return
            }
            guard available >= packetHeaderSize + length else { break }

            let flags = buffer[header + 4]
            let payloadStart = header + packetHeaderSize
            let payloadEnd = payloadStart + length
            // subdata(in:) makes a standalone Data suitable for handing to the
            // decoder queue after the receive buffer is compacted.
            let accessUnit = buffer.subdata(in: payloadStart..<payloadEnd)
            bufferOffset += packetHeaderSize + length
            lastPacketAt = DispatchTime.now().uptimeNanoseconds

            onAccessUnit?(accessUnit, (flags & 0x01) != 0)
        }

        // Compact occasionally rather than removing bytes for every frame.
        if bufferOffset >= buffer.count {
            buffer = Data()
            bufferOffset = 0
        } else if bufferOffset >= 512 * 1024 {
            buffer = buffer.subdata(
                in: (buffer.startIndex + bufferOffset)..<buffer.endIndex
            )
            bufferOffset = 0
        }
    }

    private static func decodeServerError(_ body: Data) -> (message: String?, code: String?) {
        guard !body.isEmpty else { return (nil, nil) }
        if let decoded = try? JSONDecoder().decode(StreamServerErrorBody.self, from: body) {
            return (decoded.message, decoded.code)
        }
        let text = String(data: body.prefix(4096), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false ? text : nil, nil)
    }

    private static func networkErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        switch nsError.code {
        case NSURLErrorCannotConnectToHost:
            return "无法连接电脑（连接被拒绝）。请确认服务器地址/端口正确，且「掌上遥控」正在运行。"
        case NSURLErrorTimedOut:
            return "连接电脑超时。请检查 USB 网桥（192.168.137.1）或局域网是否可达。"
        case NSURLErrorNotConnectedToInternet:
            return "没有可用网络。请连接电脑的 USB 网桥或同一局域网。"
        case NSURLErrorNetworkConnectionLost:
            return "与电脑的连接中断，正在重新连接。"
        case NSURLErrorCannotFindHost:
            return "找不到电脑主机，请检查服务器地址。"
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return "系统阻止了明文 HTTP 连接，请检查 Info.plist 的 App Transport Security 设置。"
        default:
            return "连接电脑失败：\(error.localizedDescription)"
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard isActive, dataTask === task else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            reportFailureLocked("服务器返回了非 HTTP 响应。", isAuth: false)
            return
        }

        httpStatus = http.statusCode
        if http.statusCode == 200 {
            buffer = Data()
            bufferOffset = 0
            errorBody = Data()
            lastPacketAt = DispatchTime.now().uptimeNanoseconds

            let width = Int(http.value(forHTTPHeaderField: "x-video-width") ?? "")
            let height = Int(http.value(forHTTPHeaderField: "x-video-height") ?? "")
            if let width = width, let height = height, width > 0, height > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.onVideoInfo?(width, height)
                }
            }
            completionHandler(.allow)
        } else {
            errorBody = Data()
            // Allow the (small) JSON error body to arrive in didReceive data.
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard isActive, dataTask === task else { return }
        guard let status = httpStatus else { return }

        if status != 200 {
            if errorBody.count < 32 * 1024 {
                errorBody.append(data.prefix(32 * 1024 - errorBody.count))
            }
            return
        }

        guard !data.isEmpty else { return }
        buffer.append(data)
        parseBufferLocked()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard isActive, task === self.task else { return }

        if let status = httpStatus, status != 200 {
            let decoded = Self.decodeServerError(errorBody)
            if status == 401 {
                let message = decoded.message ?? "配对令牌无效或已过期，请在设置中更新 pairToken。"
                reportFailureLocked(message, isAuth: true)
            } else if status == 503 {
                let message = decoded.message ?? "电脑上的 H.264 编码器未就绪（HTTP 503）。"
                reportFailureLocked(message, isAuth: false)
            } else {
                let message = decoded.message ?? "电脑返回 HTTP \(status)。"
                reportFailureLocked(message, isAuth: false)
            }
            return
        }

        if let error = error {
            if (error as NSError).code == NSURLErrorCancelled { return }
            reportFailureLocked(Self.networkErrorMessage(error), isAuth: false)
        } else {
            reportFailureLocked("视频流已结束（服务器关闭了连接），正在重新连接。", isAuth: false)
        }
    }
}
