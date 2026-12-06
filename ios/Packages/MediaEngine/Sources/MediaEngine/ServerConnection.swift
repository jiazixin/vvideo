import Foundation

/// A failed HTTP request with the server's diagnostic correlation ID.
public struct ServiceError: Error, Sendable {
    public let status: Int
    public let code: String
    public let requestID: String
    public let retryAfter: TimeInterval?
    struct Envelope: Decodable {
        let error: Detail
        enum CodingKeys: String, CodingKey { case error }
        struct Detail: Decodable {
            let code: String
            enum CodingKeys: String, CodingKey { case code }
        }
    }
}

/// One authenticated origin. Credentials never appear in a generated URL.
public final class ServerConnection: Sendable, CustomStringConvertible {
    public let origin: URL
    private let token: String
    private let reader = HTTPBodyReader()
    private let session: URLSession
    public var description: String { "ServerConnection(redacted)" }

    public init(origin: URL, token: String, configuration: URLSessionConfiguration = .ephemeral) {
        self.origin = origin
        self.token = token
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 120
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: reader, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    /// Downloads large originals to a temporary file and exposes a mapped, version-checked image source.
    @concurrent public func downloadImage(_ request: URLRequest, expected: Int64) async throws -> Data {
        guard let url = request.url, url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port,
            expected > 0
        else { throw URLError(.badURL) }
        do {
            if let free = try URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                .volumeAvailableCapacity,
                expected > max(0, Int64(free) - 256_000_000)
            {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            let (data, http) = try await reader.receive(session.downloadTask(with: request), limit: expected)
            guard http.statusCode == 200 else { throw Self.serviceError(http, data: data) }
            guard
                let version = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                    $0.name == "version"
                })?.value, http.value(forHTTPHeaderField: "ETag") == "\"\(version)\"", data.count == expected
            else { throw URLError(.badServerResponse) }
            return data
        } catch let error as URLError where error.code == .cancelled { throw CancellationError() }
    }

    /// Constructs a URL from validated individual path segments and query items.
    public func request(_ segments: [String], query: [String: String] = [:]) throws -> URLRequest {
        guard segments.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." && !$0.contains("/") }) else {
            throw URLError(.badURL)
        }
        let path = segments.reduce(origin.appending(path: "api")) { $0.appending(path: $1) }
        guard var components = URLComponents(url: path, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        components.queryItems =
            query.isEmpty ? nil : query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw URLError(.badURL) }
        var result = URLRequest(url: url)
        result.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return result
    }

    /// Reads a bounded response off the calling actor. Only safe transient GETs are retried.
    @concurrent public func read(_ request: URLRequest, limit: Int, retry: Bool = true, binary: Bool = false)
        async throws -> (
            Data, HTTPURLResponse
        )
    {
        guard let url = request.url, url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port
        else { throw URLError(.badURL) }
        for attempt in 0...2 {
            do {
                let (data, http) =
                    try await
                    (binary
                    ? reader.receive(session.dataTask(with: request), limit: Int64(limit))
                    : jsonBytes(request, limit: limit))
                guard (200..<300).contains(http.statusCode) else { throw Self.serviceError(http, data: data) }
                return (data, http)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                let failure = error as? ServiceError
                let transient =
                    failure.map { [429, 503].contains($0.status) }
                    ?? ((error as? URLError).map {
                        [
                            .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                            .cannotFindHost,
                        ].contains($0.code)
                    } ?? false)
                guard retry, attempt < 2, transient else { throw error }
                let wait = failure?.retryAfter ?? (0.5 * Double(attempt + 1) * Double.random(in: 1...1.2))
                guard (0...10).contains(wait) else { throw error }
                try await Task.sleep(for: .seconds(wait))
            }
        }
        throw URLError(.badServerResponse)
    }
    private func jsonBytes(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let maximum = (200..<300).contains(http.statusCode) ? limit : 65_536
        guard http.expectedContentLength <= Int64(maximum) else {
            stream.task.cancel()
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        for try await byte in stream {
            guard data.count < maximum else {
                stream.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return (data, http)
    }

    private static func serviceError(_ http: HTTPURLResponse, data: Data) -> ServiceError {
        // Intermediaries may return an HTML error page.
        let detail = try? JSONDecoder().decode(ServiceError.Envelope.self, from: data)
        return ServiceError(
            status: http.statusCode, code: detail?.error.code ?? "invalid_response",
            requestID: http.value(forHTTPHeaderField: "X-Request-ID") ?? "",
            retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
    }

}
