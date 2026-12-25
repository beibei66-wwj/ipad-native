import Foundation
import CoreGraphics

struct RemoteStatusSnapshot {
    let paused: Bool
    let pausedBy: String
    let inputElevated: Bool
    let inputElevating: Bool
    let inputElevationError: String
    let cursor: CGPoint
}

struct RemoteElevationResult {
    let elevated: Bool
    let pending: Bool
    let message: String?
}

enum RemoteControlError: Error {
    case unauthorized(String)
    case failed(String)

    var message: String {
        switch self {
        case .unauthorized(let message), .failed(let message):
            return message
        }
    }
}

private struct RemoteStatusWire: Decodable {
    let ok: Bool?
    let message: String?
    let paused: Bool?
    let pausedBy: String?
    let inputElevated: Bool?
    let inputElevating: Bool?
    let inputElevationError: String?
    let cursor: RemoteCursorWire?
}

private struct RemoteCursorWire: Decodable {
    let x: Double?
    let y: Double?
}

private struct RemoteElevationWire: Decodable {
    let ok: Bool?
    let elevated: Bool?
    let pending: Bool?
    let message: String?
    let code: String?
}

private struct RemoteErrorWire: Decodable {
    let ok: Bool?
    let message: String?
    let code: String?
}

/// Small non-video control channel for `GET /api/status` and
/// `POST /api/input/elevate`. It never touches the H.264 stream.
final class RemoteControlClient {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4.0
        configuration.timeoutIntervalForResource = 8.0
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func fetchStatus(
        endpoint: RemoteEndpoint,
        timeout: TimeInterval = 3.0,
        completion: @escaping (Result<RemoteStatusSnapshot, RemoteControlError>) -> Void
    ) {
        guard let request = endpoint.makeRequest(
            path: "/api/status",
            method: "GET",
            timeout: timeout
        ) else {
            completion(.failure(.failed("服务器地址无效，无法读取电脑状态。")))
            return
        }

        session.dataTask(with: request) { data, response, error in
            let result = Self.parseStatus(data: data, response: response, error: error)
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }

    func requestElevation(
        endpoint: RemoteEndpoint,
        completion: @escaping (Result<RemoteElevationResult, RemoteControlError>) -> Void
    ) {
        guard let request = endpoint.makeRequest(
            path: "/api/input/elevate",
            method: "POST",
            timeout: 5.0
        ) else {
            completion(.failure(.failed("服务器地址无效，无法请求管理员输入。")))
            return
        }

        session.dataTask(with: request) { data, response, error in
            let result = Self.parseElevation(data: data, response: response, error: error)
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }

    // MARK: - Parsing

    private static func serverMessage(from data: Data?) -> String? {
        guard let data = data, !data.isEmpty else { return nil }
        if let decoded = try? JSONDecoder().decode(RemoteErrorWire.self, from: data),
           let message = decoded.message,
           !message.isEmpty {
            return message
        }
        let text = String(data: data.prefix(512), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func parseStatus(
        data: Data?,
        response: URLResponse?,
        error: Error?
    ) -> Result<RemoteStatusSnapshot, RemoteControlError> {
        if let error = error {
            return .failure(.failed("读取电脑状态失败：\(error.localizedDescription)"))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failure(.failed("电脑返回了无法识别的状态响应。"))
        }
        if http.statusCode == 401 {
            return .failure(.unauthorized(serverMessage(from: data) ?? "需要重新配对。"))
        }
        guard (200..<300).contains(http.statusCode) else {
            return .failure(.failed(serverMessage(from: data) ?? "HTTP \(http.statusCode)"))
        }
        guard let data = data,
              let wire = try? JSONDecoder().decode(RemoteStatusWire.self, from: data)
        else {
            return .failure(.failed("无法解析电脑状态响应。"))
        }
        if wire.ok == false {
            return .failure(.failed(wire.message ?? "电脑拒绝了状态请求。"))
        }

        let rawCursorX = wire.cursor?.x ?? 0.5
        let rawCursorY = wire.cursor?.y ?? 0.5
        let cursor = CGPoint(
            x: min(1.0, max(0.0, rawCursorX)),
            y: min(1.0, max(0.0, rawCursorY))
        )
        return .success(
            RemoteStatusSnapshot(
                paused: wire.paused ?? false,
                pausedBy: wire.pausedBy ?? "",
                inputElevated: wire.inputElevated ?? false,
                inputElevating: wire.inputElevating ?? false,
                inputElevationError: wire.inputElevationError ?? "",
                cursor: cursor
            )
        )
    }

    private static func parseElevation(
        data: Data?,
        response: URLResponse?,
        error: Error?
    ) -> Result<RemoteElevationResult, RemoteControlError> {
        if let error = error {
            return .failure(.failed("请求管理员输入失败：\(error.localizedDescription)"))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failure(.failed("电脑返回了无法识别的管理员输入响应。"))
        }
        if http.statusCode == 401 {
            return .failure(.unauthorized(serverMessage(from: data) ?? "需要重新配对。"))
        }
        guard let data = data,
              let wire = try? JSONDecoder().decode(RemoteElevationWire.self, from: data)
        else {
            return .failure(.failed(serverMessage(from: data) ?? "无法解析管理员输入响应。"))
        }
        guard (200..<300).contains(http.statusCode), wire.ok == true else {
            return .failure(.failed(wire.message ?? "请求管理员输入失败（HTTP \(http.statusCode)）。"))
        }
        return .success(
            RemoteElevationResult(
                elevated: wire.elevated ?? false,
                pending: wire.pending ?? false,
                message: wire.message
            )
        )
    }
}
