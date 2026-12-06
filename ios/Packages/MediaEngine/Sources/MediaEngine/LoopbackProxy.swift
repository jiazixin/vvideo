import Foundation
import Network

/// Exposes one short-lived loopback URL. Replacing it revokes all previous readers.
public actor LoopbackProxy {
    private let source: RangeSource
    private let queue = DispatchQueue(label: "vvideo.range.socket")
    private var listener: NWListener?
    private var workers: [UUID: (NWConnection, Task<Void, Never>)] = [:]
    private var session = UUID()
    public init(connection: ServerConnection, cache: BlockCache) { source = RangeSource(connection, cache: cache) }

    public func open(_ item: MediaResource, onRevision: @escaping @Sendable (MediaResource) async -> Void = { _ in })
        async throws -> URL
    {
        stop()
        let token = session
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        listener = server
        let (ready, signal) = AsyncThrowingStream<UInt16, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        server.stateUpdateHandler = { [weak server] state in
            switch state {
            case .ready:
                if let port = server?.port?.rawValue {
                    signal.yield(port)
                    signal.finish()
                }
            case .failed(let error), .waiting(let error): signal.finish(throwing: error)
            case .cancelled: signal.finish(throwing: CancellationError())
            default: break
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection, item: item, token: token, onRevision: onRevision) }
        }
        server.start(queue: queue)
        var iterator = ready.makeAsyncIterator()
        guard let port = try await iterator.next(), token == session,
            let url = URL(string: "http://127.0.0.1:\(port)/\(token.uuidString)")
        else { throw CancellationError() }
        return url
    }

    /// Cancels client sockets synchronously with revocation of the session path.
    public func stop() {
        session = UUID()
        listener?.cancel()
        listener = nil
        for (socket, worker) in workers.values {
            socket.cancel()
            worker.cancel()
        }
        workers.removeAll()
    }

    private func accept(
        _ socket: NWConnection, item: MediaResource, token: UUID,
        onRevision: @escaping @Sendable (MediaResource) async -> Void
    ) {
        guard token == session, workers.count < 8 else {
            socket.cancel()
            return
        }
        let id = UUID()
        socket.start(queue: queue)
        let worker = Task {
            defer {
                socket.cancel()
                workers.removeValue(forKey: id)
            }
            await serve(socket, item: item, path: "/" + token.uuidString, onRevision: onRevision)
        }
        workers[id] = (socket, worker)
    }

    private func header(_ socket: NWConnection) async throws -> String {
        let deadline = DispatchWorkItem { socket.cancel() }
        queue.asyncAfter(deadline: .now() + 10, execute: deadline)
        defer { deadline.cancel() }
        var bytes = Data()
        while bytes.count < 8192 {
            let chunk: Data = try await withCheckedThrowingContinuation { reply in
                socket.receive(minimumIncompleteLength: 1, maximumLength: 8192 - bytes.count) { data, _, _, error in
                    if let error {
                        reply.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        reply.resume(returning: data)
                    } else {
                        reply.resume(throwing: URLError(.networkConnectionLost))
                    }
                }
            }
            bytes.append(chunk)
            if let range = bytes.range(of: Data("\r\n\r\n".utf8)),
                let header = String(data: bytes[..<range.lowerBound], encoding: .utf8)
            {
                return header
            }
        }
        throw RangeFailure.invalid
    }

    private func send(_ data: Data, on socket: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            socket.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error { reply.resume(throwing: error) } else { reply.resume() }
                })
        }
    }

    private func serve(
        _ socket: NWConnection, item: MediaResource, path: String,
        onRevision: @escaping @Sendable (MediaResource) async -> Void
    ) async {
        do {
            let request = try await header(socket)
            await respond(header: request, item: item, path: path, onRevision: onRevision) { data in
                try await self.send(data, on: socket)
            }
        } catch {
            // An incomplete request has no response framing.
        }
    }

    func respond(
        header: String, item: MediaResource, path: String,
        onRevision: @Sendable (MediaResource) async -> Void = { _ in }, write: @Sendable (Data) async throws -> Void
    ) async {
        var began = false
        do {
            let lines = header.components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ") ?? []
            guard parts.count == 3, parts[1] == path else {
                try await write(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
            guard parts[0] == "GET" || parts[0] == "HEAD" else {
                try await write(
                    Data("HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
            let headers = lines.dropFirst().compactMap { line -> (String, String)? in
                guard let split = line.firstIndex(of: ":") else { return nil }
                return (
                    line[..<split].lowercased(), line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
                )
            }
            let ranges = headers.filter { $0.0 == "range" }
            guard ranges.count <= 1 else { throw RangeFailure.invalid }
            let range = try HTTPRange(header: ranges.first?.1, size: item.size)
            let type = try await source.validate(item)
            let firstOffset = range.start / BlockCache.blockSize * BlockCache.blockSize
            var first = parts[0] == "GET" ? try await source.block(item, at: firstOffset) : nil
            let partial = !ranges.isEmpty
            let contentRange = partial ? "Content-Range: bytes \(range.start)-\(range.end)/\(item.size)\r\n" : ""
            let status = partial ? "206 Partial Content" : "200 OK"
            let fields =
                "Content-Type: \(type)\r\nETag: \"\(item.version)\"\r\nAccept-Ranges: bytes\r\nContent-Length: \(range.count)\r\n"
            try await write(Data("HTTP/1.1 \(status)\r\n\(fields)\(contentRange)Connection: close\r\n\r\n".utf8))
            began = true
            if parts[0] == "HEAD" { return }
            var cursor = range.start
            while cursor <= range.end {
                try Task.checkCancellation()
                let base = cursor / BlockCache.blockSize * BlockCache.blockSize
                let block: Data
                if let cached = first {
                    block = cached
                    first = nil
                } else {
                    block = try await source.block(item, at: base)
                }
                let start = Int(cursor - base)
                let count = min(block.count - start, Int(range.end - cursor + 1))
                guard count > 0 else { throw RangeFailure.invalidResponse }
                try await write(block.subdata(in: start..<start + count))
                cursor += Int64(count)
            }
        } catch {
            let changed = error as? RangeFailure == .changed
            if began || Task.isCancelled {
                if changed && !Task.isCancelled { await onRevision(item) }
                return
            }
            let status: String
            switch error {
            case RangeFailure.changed: status = "409 Conflict"
            case RangeFailure.invalid: status = "416 Range Not Satisfiable\r\nContent-Range: bytes */\(item.size)"
            default: status = "502 Bad Gateway"
            }
            // The peer may already have disconnected.
            try? await write(Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            if changed { await onRevision(item) }
        }
    }
}
