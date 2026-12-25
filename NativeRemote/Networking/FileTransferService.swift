import Foundation

struct RemoteFileEntry: Decodable, Identifiable {
    let name: String
    let size: Double?
    let mtime: Double?
    let isDir: Bool?

    var id: String { name }
    var isDirectory: Bool { isDir ?? false }
    var byteSize: Int64 {
        guard let size = size, size.isFinite, size > 0 else { return 0 }
        return Int64(size)
    }
}

enum FileTransferError: Error {
    case unauthorized(String)
    case failed(String)

    var message: String {
        switch self {
        case .unauthorized(let message), .failed(let message):
            return message
        }
    }
}

private struct RemoteFileListWire: Decodable {
    let ok: Bool?
    let message: String?
    let entries: [RemoteFileEntry]?
}

private struct RemoteFileOperationWire: Decodable {
    let ok: Bool?
    let message: String?
    let name: String?
}

/// Client for the separate file server on port 8796.
///
/// Assumed contract (from the task description; update against the file
/// server README when it becomes available):
///   GET  /api/files?path=                  -> {ok, entries:[{name,size,mtime,isDir}]}
///   GET  /api/download?path=               -> raw file bytes
///   POST /api/upload?path=&name=  raw body -> {ok,...}
/// All requests carry x-phone-control-pair.
final class FileTransferService {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 3600
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func listFiles(
        endpoint: RemoteEndpoint,
        path: String,
        completion: @escaping (Result<[RemoteFileEntry], FileTransferError>) -> Void
    ) {
        guard let request = endpoint.makeRequest(
            path: "/api/files",
            queryItems: [URLQueryItem(name: "path", value: path)],
            timeout: 8.0
        ) else {
            completion(.failure(.failed("文件服务地址无效。")))
            return
        }

        session.dataTask(with: request) { data, response, error in
            let result = Self.parseList(data: data, response: response, error: error)
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }

    func download(
        endpoint: RemoteEndpoint,
        path: String,
        suggestedName: String,
        completion: @escaping (Result<URL, FileTransferError>) -> Void
    ) {
        guard let request = endpoint.makeRequest(
            path: "/api/download",
            queryItems: [URLQueryItem(name: "path", value: path)],
            timeout: 600
        ) else {
            completion(.failure(.failed("文件服务地址无效。")))
            return
        }

        session.downloadTask(with: request) { temporaryURL, response, error in
            let result = Self.finalizeDownload(
                temporaryURL: temporaryURL,
                response: response,
                error: error,
                suggestedName: suggestedName
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }

    func upload(
        endpoint: RemoteEndpoint,
        directoryPath: String,
        fileURL: URL,
        completion: @escaping (Result<String, FileTransferError>) -> Void
    ) {
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty else {
            completion(.failure(.failed("无法读取所选文件名。")))
            return
        }
        guard var request = endpoint.makeRequest(
            path: "/api/upload",
            method: "POST",
            queryItems: [
                URLQueryItem(name: "path", value: directoryPath),
                URLQueryItem(name: "name", value: fileName)
            ],
            timeout: 600
        ) else {
            completion(.failure(.failed("文件服务地址无效。")))
            return
        }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let didStartSecurityScope = fileURL.startAccessingSecurityScopedResource()
        // The file server rejects chunked uploads and requires an exact
        // Content-Length. URLSession normally sets it for uploadTask(fromFile:),
        // but set it explicitly when the file size is readable.
        if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize {
            request.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")
        }
        let task = session.uploadTask(with: request, fromFile: fileURL) { data, response, error in
            if didStartSecurityScope {
                fileURL.stopAccessingSecurityScopedResource()
            }
            let result = Self.parseUpload(
                data: data,
                response: response,
                error: error,
                fileName: fileName
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }
        task.resume()
    }

    // MARK: - Parsing

    private static func serverMessage(from data: Data?) -> String? {
        guard let data = data, !data.isEmpty else { return nil }
        if let decoded = try? JSONDecoder().decode(RemoteFileOperationWire.self, from: data),
           let message = decoded.message,
           !message.isEmpty {
            return message
        }
        let text = String(data: data.prefix(1024), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func parseList(
        data: Data?,
        response: URLResponse?,
        error: Error?
    ) -> Result<[RemoteFileEntry], FileTransferError> {
        if let error = error {
            return .failure(.failed("读取文件列表失败：\(error.localizedDescription)"))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failure(.failed("文件服务返回了无法识别的响应。"))
        }
        if http.statusCode == 401 {
            return .failure(.unauthorized(serverMessage(from: data) ?? "文件服务需要重新配对。"))
        }
        guard (200..<300).contains(http.statusCode) else {
            return .failure(.failed(serverMessage(from: data) ?? "HTTP \(http.statusCode)"))
        }
        guard let data = data,
              let wire = try? JSONDecoder().decode(RemoteFileListWire.self, from: data)
        else {
            return .failure(.failed("无法解析文件列表。"))
        }
        if wire.ok == false {
            return .failure(.failed(wire.message ?? "文件服务拒绝了列表请求。"))
        }
        guard let entries = wire.entries else {
            return .failure(.failed(wire.message ?? "文件列表缺少 entries 字段。"))
        }
        return .success(entries)
    }

    private static func finalizeDownload(
        temporaryURL: URL?,
        response: URLResponse?,
        error: Error?,
        suggestedName: String
    ) -> Result<URL, FileTransferError> {
        if let error = error {
            return .failure(.failed("下载失败：\(error.localizedDescription)"))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failure(.failed("文件服务返回了无法识别的下载响应。"))
        }
        if http.statusCode == 401 || !(200..<300).contains(http.statusCode) {
            let body = temporaryURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            let message = serverMessage(from: body)
            if http.statusCode == 401 {
                return .failure(.unauthorized(message ?? "文件服务需要重新配对。"))
            }
            return .failure(.failed(message ?? "下载失败（HTTP \(http.statusCode)）。"))
        }
        guard let temporaryURL = temporaryURL else {
            return .failure(.failed("下载完成但没有收到临时文件。"))
        }

        let preferredName = suggestedName.isEmpty
            ? (http.suggestedFilename ?? "download")
            : suggestedName
        var safeName = preferredName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if safeName.isEmpty || safeName == "." || safeName == ".." {
            safeName = "download"
        }

        do {
            let fileManager = FileManager.default
            let directory = fileManager.temporaryDirectory
                .appendingPathComponent("NativeRemoteDownloads", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(safeName)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
            return .success(destination)
        } catch {
            return .failure(.failed("无法保存下载文件：\(error.localizedDescription)"))
        }
    }

    private static func parseUpload(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        fileName: String
    ) -> Result<String, FileTransferError> {
        if let error = error {
            return .failure(.failed("上传失败：\(error.localizedDescription)"))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failure(.failed("文件服务返回了无法识别的上传响应。"))
        }
        if http.statusCode == 401 {
            return .failure(.unauthorized(serverMessage(from: data) ?? "文件服务需要重新配对。"))
        }
        guard (200..<300).contains(http.statusCode) else {
            return .failure(.failed(serverMessage(from: data) ?? "上传失败（HTTP \(http.statusCode)）。"))
        }
        if let data = data,
           let decoded = try? JSONDecoder().decode(RemoteFileOperationWire.self, from: data) {
            if decoded.ok == false {
                return .failure(.failed(decoded.message ?? "文件服务拒绝了上传。"))
            }
            // The server may add a " (1)" suffix instead of overwriting; show
            // and refresh with the actual saved name.
            if let savedName = decoded.name, !savedName.isEmpty {
                return .success(savedName)
            }
        }
        return .success(fileName)
    }
}
