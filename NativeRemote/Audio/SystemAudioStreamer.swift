import Foundation
import AVFoundation

private enum SystemAudioError: LocalizedError {
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "无法创建音频播放格式。"
        }
    }
}

private struct SystemAudioErrorBody: Decodable {
    let message: String?
}

/// Downloads `GET /api/audio` (raw interleaved pcm_s16le) and plays it through
/// AVAudioEngine + AVAudioPlayerNode. All methods and URLSession callbacks run
/// on the main thread so AVAudioSession/AVAudioEngine state has one owner.
final class SystemAudioStreamer: NSObject, URLSessionDataDelegate {
    var onStatusChange: ((String) -> Void)?
    var onUnauthorized: ((String) -> Void)?

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var endpoint: RemoteEndpoint?
    private var desired = false
    private var reconnectAttempt = 0
    private var reconnectWorkItem: DispatchWorkItem?

    private var residual = Data()
    private var httpStatus: Int?
    private var errorBody = Data()
    private var rate = 48000
    private var channels = 2
    private var muted = false

    // Audio playback state. Main-thread only.
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var playerFormat: AVAudioFormat?

    func start(endpoint: RemoteEndpoint, muted: Bool) {
        self.endpoint = endpoint
        self.muted = muted
        desired = true
        reconnectAttempt = 0
        cancelReconnect()
        beginRequest()
    }

    func stop() {
        desired = false
        endpoint = nil
        reconnectAttempt = 0
        cancelReconnect()
        cleanupTransport()
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        player?.volume = muted ? 0 : 1
    }

    deinit {
        reconnectWorkItem?.cancel()
        task?.cancel()
        session?.invalidateAndCancel()
        player?.stop()
        engine?.stop()
    }

    // MARK: - Transport (main thread)

    private func beginRequest() {
        cleanupTransport()
        guard desired, let endpoint = endpoint else { return }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        residual = Data()
        httpStatus = nil
        errorBody = Data()
        reconnectAttempt = 0

        guard let request = endpoint.makeRequest(
            path: "/api/audio",
            method: "GET",
            timeout: 3600
        ) else {
            scheduleReconnect(status: "音频地址无效，正在重试…")
            return
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1

        let session = URLSession(
            configuration: configuration,
            delegate: self,
            delegateQueue: .main
        )
        let task = session.dataTask(with: request)
        self.session = session
        self.task = task
        onStatusChange?("连接中…")
        task.resume()
    }

    private func cancelReconnect() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
    }

    private func scheduleReconnect(status: String) {
        guard desired else { return }
        cleanupTransport()
        reconnectAttempt += 1
        let delay = min(3.0, 0.8 + Double(reconnectAttempt) * 0.5)
        onStatusChange?(status)
        cancelReconnect()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.desired else { return }
            self.reconnectWorkItem = nil
            self.beginRequest()
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cleanupTransport() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        residual = Data()
        httpStatus = nil
        errorBody = Data()
        teardownAudioEngine()
    }

    // MARK: - AVAudioEngine

    private func prepareAudioEngine(rate: Int, channels: Int) throws {
        teardownAudioEngine()

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playback, mode: .default, options: [])
        try audioSession.setActive(true)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(rate),
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else {
            throw SystemAudioError.invalidFormat
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        player.volume = muted ? 0 : 1
        player.play()

        self.engine = engine
        self.player = player
        self.playerFormat = format
        self.rate = rate
        self.channels = channels
        onStatusChange?("正在播放 · \(rate) Hz · \(channels) 声道")
    }

    private func teardownAudioEngine() {
        player?.stop()
        player = nil
        playerFormat = nil
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    // MARK: - PCM frame handling

    private func consumePCM(_ data: Data) {
        guard !data.isEmpty else { return }
        residual.append(data)
        let frameSize = max(1, channels * 2)
        let usableCount = residual.count - (residual.count % frameSize)
        guard usableCount > 0 else { return }

        let start = residual.startIndex
        let pcm = residual.subdata(in: start..<(start + usableCount))
        residual = residual.subdata(in: (start + usableCount)..<residual.endIndex)
        schedulePCM(pcm)
    }

    private func schedulePCM(_ data: Data) {
        guard let player = player, let format = playerFormat else { return }
        let channelCount = Int(format.channelCount)
        let frameSize = channelCount * 2
        let frameCount = data.count / frameSize
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(frameCount)
              ),
              let channelData = buffer.floatChannelData
        else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        data.withUnsafeBytes { rawBytes in
            let bytes = rawBytes.bindMemory(to: UInt8.self)
            for frame in 0..<frameCount {
                for channel in 0..<channelCount {
                    let offset = (frame * channelCount + channel) * 2
                    let raw = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                    let sample = Int16(bitPattern: raw)
                    channelData[channel][frame] = Float(sample) / 32768.0
                }
            }
        }

        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
    }

    // MARK: - URLSessionDataDelegate (main queue)

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let activeTask = task, dataTask === activeTask else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            scheduleReconnect(status: "音频响应格式无效，正在重连…")
            return
        }

        httpStatus = http.statusCode
        if http.statusCode == 200 {
            let parsedRate = Int(http.value(forHTTPHeaderField: "x-audio-rate") ?? "") ?? 48000
            let parsedChannels = Int(http.value(forHTTPHeaderField: "x-audio-channels") ?? "") ?? 2
            let safeRate = max(8000, min(192000, parsedRate))
            let safeChannels = max(1, min(8, parsedChannels))
            do {
                try prepareAudioEngine(rate: safeRate, channels: safeChannels)
                reconnectAttempt = 0
                residual = Data()
                errorBody = Data()
                completionHandler(.allow)
            } catch {
                completionHandler(.cancel)
                desired = false
                cleanupTransport()
                onStatusChange?("无法启动音频播放：\(error.localizedDescription)")
            }
        } else {
            errorBody = Data()
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let activeTask = task, dataTask === activeTask else { return }
        guard let status = httpStatus else { return }

        if status == 200 {
            consumePCM(data)
        } else if errorBody.count < 32 * 1024 {
            errorBody.append(data.prefix(32 * 1024 - errorBody.count))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let activeTask = self.task, task === activeTask else { return }

        if let status = httpStatus, status != 200 {
            let message = Self.serverMessage(from: errorBody) ?? "HTTP \(status)"
            if status == 401 {
                desired = false
                cleanupTransport()
                onUnauthorized?(Self.serverMessage(from: errorBody) ?? "需要重新配对。")
            } else {
                scheduleReconnect(status: "音频不可用（\(message)），正在重试…")
            }
            return
        }

        if let error = error {
            if (error as NSError).code == NSURLErrorCancelled { return }
            scheduleReconnect(status: "音频连接中断，正在重连…")
        } else {
            scheduleReconnect(status: "音频流已结束，正在重连…")
        }
    }

    private static func serverMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let decoded = try? JSONDecoder().decode(SystemAudioErrorBody.self, from: data),
           let message = decoded.message,
           !message.isEmpty {
            return message
        }
        let text = String(data: data.prefix(512), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
}
