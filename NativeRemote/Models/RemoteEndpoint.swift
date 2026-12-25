import Foundation

/// Connection settings as displayed in the settings sheet.
struct RemoteSettings {
    static let defaultServer = "http://192.168.137.1:8791"
    static let defaultFallbackServer = "http://192.168.1.108:8791"

    var server: String
    var pairToken: String

    /// Trims input, accepts an optional missing "http://" scheme, and extracts
    /// `?k=<pairToken>` from a pasted pairing URL when the token field is empty.
    static func normalized(server rawServer: String, token rawToken: String) -> RemoteSettings {
        var server = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)

        if !server.isEmpty, !server.contains("://") {
            server = "http://" + server
        }

        if let components = URLComponents(string: server),
           let pastedToken = components.queryItems?.first(where: { $0.name == "k" })?.value,
           !pastedToken.isEmpty {
            var origin = URLComponents()
            origin.scheme = components.scheme?.lowercased()
            origin.host = components.host
            origin.port = components.port
            if let originString = origin.string, !originString.isEmpty {
                server = originString
            }
            if token.isEmpty {
                token = pastedToken
            }
        }

        if let components = URLComponents(string: server),
           let host = components.host,
           !host.isEmpty,
           let endpoint = RemoteEndpoint(server: server, pairToken: token.isEmpty ? "probe" : token) {
            server = endpoint.baseURL.absoluteString
        }

        return RemoteSettings(server: server, pairToken: token)
    }
}

/// A validated origin + pair token. Every request carries the pair token in
/// `x-phone-control-pair`; `?k=` only works for the HTML entry page and is
/// ignored by `/api/h264` and `/api/input` on the PC server.
struct RemoteEndpoint: Equatable {
    let baseURL: URL
    let pairToken: String

    init?(server: String, pairToken: String) {
        var server = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = pairToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if server.isEmpty || token.isEmpty { return nil }
        if !server.contains("://") { server = "http://" + server }

        guard let parsed = URLComponents(string: server),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host,
              !host.isEmpty
        else { return nil }

        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = parsed.port
        guard let originURL = origin.url else { return nil }

        self.baseURL = originURL
        self.pairToken = token
    }

    func makeRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval = 3.0
    ) -> URLRequest? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else { return nil }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = method
        request.setValue(pairToken, forHTTPHeaderField: "x-phone-control-pair")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body = body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

enum RemoteSettingsKeys {
    static let server = "com.dsh.phonecontrol.native.serverURL"
    static let fallbackServer = "com.dsh.phonecontrol.native.fallbackServerURL"
    static let pairToken = "com.dsh.phonecontrol.native.pairToken"
    static let gamepadAvailable = "com.dsh.phonecontrol.native.gamepadAvailable"
}
