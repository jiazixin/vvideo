import Foundation
import Synchronization
import Testing

@testable import MediaEngine

private final class RangeFixture: URLProtocol {
    struct Reply: Sendable {
        let status: Int
        let fields: [String: String]
        let data: Data
    }
    typealias Handler = @Sendable (URLRequest) -> Reply?
    static let handlers = Mutex<[String: Handler]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let host = request.url?.host, let handler = Self.handlers.withLock({ $0[host] }),
            let reply = handler(request), let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.fields)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.data.isEmpty { client?.urlProtocol(self, didLoad: reply.data) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private struct Fixture {
    let connection: ServerConnection
    let cache: BlockCache
    let item: MediaResource
    let root: URL
    let host: String
    init(_ handler: @escaping RangeFixture.Handler) throws {
        let host = UUID().uuidString.lowercased() + ".invalid"
        self.host = host
        let origin = try #require(URL(string: "https://" + host))
        RangeFixture.handlers.withLock { $0[host] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RangeFixture.self]
        connection = ServerConnection(origin: origin, token: "synthetic", configuration: config)
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        cache = BlockCache(root: root, budget: 2_000_000, freeSpace: { _ in 1_000_000_000 })
        item = MediaResource(
            serverID: host, libraryID: "library", mediaID: "movie", version: "one", size: 8, durationMS: 1000,
            name: "movie.mp4")
    }
    func clean() {
        RangeFixture.handlers.withLock { $0[host] = nil }
        try? FileManager.default.removeItem(at: root)
    }
    static func success(_ request: URLRequest) -> RangeFixture.Reply {
        let head = request.httpMethod == "HEAD"
        return .init(
            status: head ? 200 : 206,
            fields: [
                "ETag": "\"one\"", "Content-Type": "video/mp4", "Content-Length": "8", "Content-Range": "bytes 0-7/8",
            ], data: head ? Data() : Data(0..<8))
    }
}

struct RangeSourceTests {
    @Test func nativeRouteAndSingleFallback() {
        for name in ["a.mp4", "a.MOV", "a.m4v"] { #expect(PlaybackRoute.select(name: name) == .native) }
        for name in ["a.mkv", "a.webm", "a.ts", "a.m2ts", "a.avi"] { #expect(PlaybackRoute.select(name: name) == .mpv) }
        #expect(PlaybackRoute.native.fallback == .mpv)
        #expect(PlaybackRoute.mpv.fallback == nil)
    }
    @Test func ranges() throws {
        #expect(try HTTPRange(header: "bytes=-3", size: 8).start == 5)
        #expect(try HTTPRange(header: "bytes=2-99", size: 8).end == 7)
        #expect(try HTTPRange(header: "bytes=0-", size: 8).count == 8)
        for bad in ["bytes=8-", "bytes=5-2", "bytes=-0", "bytes=+1-3", "bytes=1-2,4-6"] {
            #expect(throws: RangeFailure.invalid) { try HTTPRange(header: bad, size: 8) }
        }
    }
    @Test func authenticatedAlignedBlocksAndRevocation() async throws {
        let changed = Mutex(false)
        let reads = Mutex(0)
        let fixture = try Fixture { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
            #expect(request.url?.query == "version=one")
            if changed.withLock({ $0 }) {
                return .init(status: 409, fields: [:], data: Data(#"{"error":{"code":"revision_changed"}}"#.utf8))
            }
            if request.httpMethod != "HEAD" {
                #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-7")
                reads.withLock { $0 += 1 }
            }
            return Fixture.success(request)
        }
        defer { fixture.clean() }
        let source = RangeSource(fixture.connection, cache: fixture.cache)
        #expect(try await source.validate(fixture.item) == "video/mp4")
        #expect(try await source.block(fixture.item, at: 0) == Data(0..<8))
        #expect(try await source.block(fixture.item, at: 0) == Data(0..<8))
        #expect(reads.withLock { $0 } == 1)
        changed.withLock { $0 = true }
        await #expect(throws: RangeFailure.changed) { try await source.validate(fixture.item) }
        #expect(try await fixture.cache.usage() == 0)
    }
    @Test func playbackAndPrefetchShareBlock() async throws {
        let reads = Mutex(0)
        let fixture = try Fixture { request in
            reads.withLock { $0 += 1 }
            return Fixture.success(request)
        }
        defer { fixture.clean() }
        try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    try await RangeSource(fixture.connection, cache: fixture.cache).block(fixture.item, at: 0)
                }
            }
            for try await block in group { #expect(block == Data(0..<8)) }
        }
        #expect(reads.withLock { $0 } == 1)
    }
    @Test func boundedTransportReportsCorrelationAndSize() async throws {
        let fixture = try Fixture { _ in
            .init(
                status: 401, fields: ["X-Request-ID": "test-request"],
                data: Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
        defer { fixture.clean() }
        let request = try fixture.connection.request(["libraries"])
        do {
            _ = try await fixture.connection.read(request, limit: 1)
            Issue.record("Expected HTTP 401")
        } catch let error as ServiceError {
            #expect(error.status == 401 && error.code == "unauthenticated" && error.requestID == "test-request")
        }
        RangeFixture.handlers.withLock { $0[fixture.host] = Fixture.success }
        await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
            try await fixture.connection.read(request, limit: 4)
        }
    }
    @Test func rejectWrongETagAndOffsets() async throws {
        for wrongTag in [true, false] {
            let fixture = try Fixture { _ in
                .init(
                    status: 206, fields: ["ETag": wrongTag ? "\"other\"" : "\"one\"", "Content-Range": "bytes 1-7/8"],
                    data: Data(0..<8))
            }
            defer { fixture.clean() }
            let source = RangeSource(fixture.connection, cache: fixture.cache)
            await #expect(throws: wrongTag ? RangeFailure.changed : .invalidResponse) {
                try await source.block(fixture.item, at: 0)
            }
            #expect(try await fixture.cache.usage() == 0)
        }
    }
    @Test func responseFramingWithoutSocket() async throws {
        let revoked = Mutex(false)
        let fixture = try Fixture { request in
            revoked.withLock { $0 } ? .init(status: 409, fields: [:], data: Data()) : Fixture.success(request)
        }
        defer { fixture.clean() }
        let proxy = LoopbackProxy(connection: fixture.connection, cache: fixture.cache)
        func wire(_ header: String) async -> Data {
            let bytes = Mutex(Data())
            await proxy.respond(header: header, item: fixture.item, path: "/session") { chunk in
                bytes.withLock { $0.append(chunk) }
            }
            return bytes.withLock { $0 }
        }
        let data = await wire("GET /session HTTP/1.1\r\nRange: bytes=2-4")
        let split = try #require(data.range(of: Data("\r\n\r\n".utf8)))
        #expect(data.suffix(from: split.upperBound) == Data([2, 3, 4]))
        let headers = String(decoding: data[..<split.lowerBound], as: UTF8.self)
        #expect(
            headers.hasPrefix("HTTP/1.1 206") && headers.contains("Content-Range: bytes 2-4/8")
                && headers.contains("ETag: \"one\""))
        #expect(await wire("GET /other HTTP/1.1").starts(with: Data("HTTP/1.1 404".utf8)))
        #expect(await wire("GET /session HTTP/1.1\r\nRange: bytes=9-").starts(with: Data("HTTP/1.1 416".utf8)))
        revoked.withLock { $0 = true }
        #expect(await wire("HEAD /session HTTP/1.1").starts(with: Data("HTTP/1.1 409".utf8)))
        #expect(try await fixture.cache.usage() == 0)
    }
    @Test func conflictOnFirstGetCanStillReturn409() async throws {
        let fixture = try Fixture { request in
            request.httpMethod == "HEAD"
                ? Fixture.success(request)
                : .init(status: 409, fields: [:], data: Data(#"{"error":{"code":"revision_changed"}}"#.utf8))
        }
        defer { fixture.clean() }
        let proxy = LoopbackProxy(connection: fixture.connection, cache: fixture.cache)
        let output = Mutex(Data())
        let changes = Mutex<[String]>([])
        await proxy.respond(
            header: "GET /test HTTP/1.1", item: fixture.item, path: "/test",
            onRevision: { item in changes.withLock { $0.append(item.version) } },
            write: { bytes in output.withLock { $0.append(bytes) } })
        #expect(output.withLock { $0.starts(with: Data("HTTP/1.1 409".utf8)) })
        #expect(changes.withLock { $0 } == ["one"])
    }
    @Test func originalImageChecksVersionAndDeclaredLength() async throws {
        let tag = Mutex("one")
        let fixture = try Fixture { _ in
            .init(
                status: 200, fields: ["ETag": "\"\(tag.withLock { $0 })\"", "Content-Length": "8"], data: Data(0..<8))
        }
        defer { fixture.clean() }
        let request = try fixture.item.request("bytes", connection: fixture.connection)
        #expect(try await fixture.connection.downloadImage(request, expected: 8) == Data(0..<8))
        tag.withLock { $0 = "two" }
        await #expect(throws: URLError(.badServerResponse)) {
            try await fixture.connection.downloadImage(request, expected: 8)
        }
        await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
            try await fixture.connection.downloadImage(request, expected: 4)
        }
    }
    @Test func loopbackHonorsPathAndPartialContent() async throws {
        let changed = Mutex(false)
        let fixture = try Fixture { request in
            if changed.withLock({ $0 }) { return .init(status: 409, fields: [:], data: Data()) }
            return Fixture.success(request)
        }
        defer { fixture.clean() }
        let proxy = LoopbackProxy(connection: fixture.connection, cache: fixture.cache)
        let url = try await proxy.open(fixture.item)
        #expect(url.host == "127.0.0.1")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("bytes=2-4", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag") == "\"one\"")
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") == "bytes 2-4/8")
        #expect(data == Data([2, 3, 4]))
        let (_, denied) = try await session.data(from: url.appending(path: "invalid"))
        #expect((denied as? HTTPURLResponse)?.statusCode == 404)
        changed.withLock { $0 = true }
        let (_, conflict) = try await session.data(for: request)
        #expect((conflict as? HTTPURLResponse)?.statusCode == 409)
        await proxy.stop()
    }
    @Test func preloaderCancelsPendingIndex() async throws {
        let (events, signal) = AsyncStream<Void>.makeStream()
        let reads = Mutex(0)
        let fixture = try Fixture { request in
            if request.url?.lastPathComponent == "index" {
                signal.yield()
                return nil
            }
            reads.withLock { $0 += 1 }
            return Fixture.success(request)
        }
        defer {
            fixture.clean()
            signal.finish()
        }
        let preload = NeighborPreloader(connection: fixture.connection, cache: fixture.cache)
        await preload.select(fixture.item)
        var iterator = events.makeAsyncIterator()
        await iterator.next()
        await preload.cancel()
        #expect(reads.withLock { $0 } == 0)
        #expect(try await fixture.cache.usage() == 0)
    }
    @Test(.timeLimit(.minutes(1))) func neighborWritesHintThenOpeningToPlaybackCache() async throws {
        let block = BlockCache.blockSize
        let size = block + 8
        let seen = Mutex<[String]>([])
        let (events, signal) = AsyncStream<Void>.makeStream()
        let fixture = try Fixture { request in
            if request.url?.lastPathComponent == "index" {
                seen.withLock { $0.append("index") }
                let hints =
                    "{\"version\":\"one\",\"size_bytes\":\(size),\"ranges\":[{\"offset_bytes\":\(block),\"length_bytes\":8}]}"
                return .init(status: 200, fields: [:], data: Data(hints.utf8))
            }
            let range = request.value(forHTTPHeaderField: "Range") ?? ""
            seen.withLock { $0.append(range) }
            let first = range == "bytes=0-\(block - 1)"
            if first { signal.yield() }
            return .init(
                status: 206,
                fields: [
                    "ETag": "\"one\"", "Content-Range": "bytes \(first ? 0 : block)-\(first ? block-1:size-1)/\(size)",
                ], data: Data(repeating: 42, count: Int(first ? block : 8)))
        }
        defer {
            signal.finish()
            fixture.clean()
        }
        let item = MediaResource(
            serverID: "test", libraryID: "lib", mediaID: "movie", version: "one", size: size, durationMS: 60_000,
            name: "movie.mkv")
        let preloader = NeighborPreloader(connection: fixture.connection, cache: fixture.cache)
        await preloader.select(item)
        for await _ in events { break }
        _ = try await RangeSource(fixture.connection, cache: fixture.cache).block(item, at: 0)
        await preloader.cancel()
        #expect(seen.withLock { $0 } == ["index", "bytes=\(block)-\(size-1)", "bytes=0-\(block-1)"])
        #expect(try await fixture.cache.usage() == size)
    }
    @Test func hintsPrecedeOpeningAndBudgetIsBounded() {
        let step = BlockCache.blockSize
        let size = step * 100
        let item = MediaResource(
            serverID: "a", libraryID: "b", mediaID: "c", version: "v", size: size, durationMS: 30_000, name: "x.ts")
        let hints = IndexHints(
            version: "v", size: size,
            ranges: [.init(offset: size - 3, length: 3), .init(offset: 0, length: 4), .init(offset: -1, length: 3)])
        let blocks = hints.blocks(for: item)
        #expect(blocks.prefix(2) == [size - step, 0])
        #expect(Set(blocks).count == blocks.count && blocks.count <= 32)
        #expect(IndexHints(version: "other", size: size, ranges: []).blocks(for: item).isEmpty)
    }
    @Test func diskLRURestartAndClearRefuseLateWrite() async throws {
        let fixture = try Fixture { _ in nil }
        defer { fixture.clean() }
        let cache = fixture.cache
        let epoch = await cache.generation
        for key in ["a", "b", "c"] { try await cache.store(Data([1, 2]), key: key, offset: 0, epoch: epoch) }
        _ = try await cache.read(key: "a", offset: 0)
        try await cache.resize(to: 4)
        #expect(try await cache.read(key: "b", offset: 0) == nil)
        #expect(try await BlockCache(root: fixture.root, budget: 4).usage() == 4)
        try await cache.clear()
        await #expect(throws: CancellationError.self) {
            try await cache.store(Data([3]), key: "c", offset: 0, epoch: epoch)
        }
        #expect(try await cache.usage() == 0)
    }
}
