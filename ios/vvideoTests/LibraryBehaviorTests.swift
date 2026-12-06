import Foundation
import MediaEngine
import Synchronization
import Testing

@testable import vvideo

private final class LibraryFixture: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (Int, Data)
    static let handlers = Mutex<[String: Handler]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let host = url.host, let handler = Self.handlers.withLock({ $0[host] }),
            case (let status, let data) = handler(request),
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["X-Request-ID": "test-id"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@MainActor struct LibraryBehaviorTests {
    static let item = Data(
        #"{"id":"a","library_id":"lib","directory_id":1,"version":"v","name":"test","kind":"future","status":"ready","width":160,"height":90,"rotation":90,"size_bytes":10,"effective_at":"2026-10-27T08:00:00.123Z","modified_at":"2026-10-27T08:00:00.000Z","future":true}"#
            .utf8)
    @Test func contractAndTime() throws {
        let media = try LibraryAPI.decoder().decode(Media.self, from: Self.item)
        #expect(media.kind == .unknown)
        #expect(abs(media.effectiveAt.timeIntervalSince(media.modifiedAt) - 0.123) < 0.00001)
        #expect(media.ratio == 90.0 / 160)
        #expect(media.capturedRaw == nil)
        let cursor = try Bookmark.cursor(for: media, revision: 6, sort: MediaSort())
        #expect(!cursor.contains("="))
        let padded =
            cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - cursor.count % 4) % 4)
        let raw = try #require(Data(base64Encoded: padded))
        let fields = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(fields["key"] as? String == "1793088000123000000")
    }

    @Test func connectionValidation() throws {
        var form = ConnectionForm(scheme: "https", host: "::1", port: "", token: "synthetic")
        #expect(try form.address().absoluteString == "https://[::1]")
        for host in ["nas.local:80", "host/path", "user@host", "bad#fragment", "bad..host", "[invalid]"] {
            form.host = host
            #expect(throws: SettingsError.self) { try form.address() }
        }
        form.host = "NAS.local"
        form.port = "65536"
        #expect(throws: SettingsError.self) { try form.address() }
        form.port = "443"
        #expect(try form.address().absoluteString == "https://nas.local:443")
        for token in ["", "a b", "\n", String(repeating: "a", count: 4097)] {
            form.token = token
            #expect(throws: SettingsError.self) { try form.validateToken() }
        }
    }

    @Test func bidirectionalEvictionAndBeginning() {
        var window = PageWindow<Folder>()
        func page(_ i: Int64) -> CursorPage<Folder> {
            CursorPage(
                items: [Folder(id: i, libraryID: "lib", parentID: nil, name: "f", revision: 1, coverVersion: nil)],
                next: String(i + 1), previous: String(i - 1), directory: nil, anchor: nil, anchorFound: nil,
                healthy: nil)
        }
        window.reset(page(1), fromStart: true)
        #expect(window.atStart)
        for i: Int64 in 2...4 { window.add(page(i), before: false) }
        #expect(window.items.map(\.id) == [2, 3, 4])
        #expect(window.previous == "1" && !window.atStart)
        window.add(page(1), before: true)
        #expect(window.items.map(\.id) == [1, 2, 3])
        window.add(
            CursorPage(
                items: [], next: nil, previous: nil, directory: nil, anchor: nil, anchorFound: nil, healthy: nil),
            before: true)
        #expect(window.atStart && window.next == "4")
    }
    @Test func sqliteReopensAndScopesToLibraryAndServer() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "bookmarks.sqlite")
        let folder = Folder(id: 6, libraryID: "abc", parentID: nil, name: "abc", revision: 9, coverVersion: nil)
        let entry = Bookmark(
            sort: .init(field: .mtime, ascending: false), anchor: "anchor", neighbor: "neighbor", fallback: "key",
            offset: 44, width: 430, groupIndex: 3, revision: 9)
        try await BookmarkStore(url: url).write(entry, server: "A", folder: folder)
        let store = BookmarkStore(url: url)
        #expect(try await store.read(server: "A", folder: folder) == entry)
        #expect(try await store.read(server: "B", folder: folder) == nil)
    }
    @Test func missingAnchorRetriesNeighborAnd409ReplacesWindow() async throws {
        let host = UUID().uuidString.lowercased() + ".invalid"
        let origin = try #require(URL(string: "https://" + host))
        let calls = Mutex<[String]>([])
        let raw = String(decoding: Self.item, as: UTF8.self)
        let directory = #"{"id":1,"library_id":"lib","name":"F","revision":2}"#
        LibraryFixture.handlers.withLock {
            $0[host] = { request in
                guard let url = request.url else { return (500, Data()) }
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func param(_ key: String) -> String? { q.first { $0.name == key }?.value }
                if url.lastPathComponent == "children" { return (200, Data(#"{"items":[]}"#.utf8)) }
                if param("cursor") != nil { return (409, Data(#"{"error":{"code":"revision_changed"}}"#.utf8)) }
                let anchor = param("anchor") ?? "first"
                calls.withLock { $0.append(anchor) }
                let found = anchor == "neighbor" || anchor == "a"
                return (
                    200,
                    Data(
                        "{\"directory\":\(directory),\"healthy\":true,\"anchor_found\":\(found),\"anchor\":\"a\",\"next_cursor\":\"next\",\"previous_cursor\":\"prev\",\"items\":[\(raw)]}"
                            .utf8)
                )
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LibraryFixture.self]
        let api = LibraryAPI(connection: ServerConnection(origin: origin, token: "synthetic", configuration: config))
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            LibraryFixture.handlers.withLock { $0[host] = nil }
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removeObject(forKey: PreferenceKey.lastFolder(origin.absoluteString))
        }
        let folder = try LibraryAPI.decoder().decode(Folder.self, from: Data(directory.utf8))
        let store = BookmarkStore(url: dir.appending(path: "db"))
        try await store.write(
            Bookmark(sort: MediaSort(), anchor: "gone", neighbor: "neighbor", fallback: "persisted"),
            server: origin.absoluteString, folder: folder)
        let model = DirectoryModel(api: api, folder: folder, bookmarks: store, offsets: FolderOffsets())
        await model.open(resume: true, initial: true)
        #expect(model.healthy && !model.media.atStart)
        #expect(calls.withLock { $0 } == ["gone", "neighbor"])
        model.record(
            ListPosition(row: "ma", offset: 2, width: 400), item: model.media.items.first, neighbor: nil, index: 0)
        await model.page(before: false, folders: false)
        #expect(calls.withLock { $0.last } == "a")
        #expect(model.media.pages.count == 1 && model.media.items.map(\.id) == ["a"])
    }
    @Test func offlineRefreshPreservesSavedBookmark() async throws {
        let host = UUID().uuidString.lowercased() + ".invalid"
        let origin = try #require(URL(string: "https://" + host))
        let folder = Folder(id: 1, libraryID: "lib", parentID: nil, name: "test", revision: 7, coverVersion: nil)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            LibraryFixture.handlers.withLock { $0[host] = nil }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        LibraryFixture.handlers.withLock {
            $0[host] = { request in
                let page =
                    request.url?.lastPathComponent == "children"
                    ? #"{"items":[]}"# : #"{"items":[],"healthy":false,"anchor_found":false}"#
                return (200, Data(page.utf8))
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LibraryFixture.self]
        let api = LibraryAPI(connection: ServerConnection(origin: origin, token: "synthetic", configuration: config))
        let store = BookmarkStore(url: directory.appending(path: "browse.sqlite"))
        let original = Bookmark(sort: MediaSort(field: .name, ascending: false), anchor: "retained", offset: 20)
        try await store.write(original, server: origin.absoluteString, folder: folder)
        let model = DirectoryModel(
            api: api, folder: folder, bookmarks: store, offsets: FolderOffsets(), defaults: defaults)
        await model.open(resume: true, initial: true)
        model.record(ListPosition(row: "empty", offset: 0, width: 400), item: nil, neighbor: nil, index: 0)
        model.flush()
        #expect(!model.healthy && model.message != nil)
        #expect(try await store.read(server: origin.absoluteString, folder: folder) == original)
        #expect(defaults.object(forKey: PreferenceKey.lastFolder(origin.absoluteString)) == nil)
    }
    @Test func gestureChainsAndBounds() {
        var chain = SeekChain()
        #expect(chain.tap(forward: true, time: 1) == 15)
        _ = chain.tap(forward: true, time: 1.5)
        #expect(chain.label(at: 1.6) == 30)
        #expect(chain.tap(forward: false, time: 1.7) == -15)
        #expect(chain.label(at: 2.4) == 0)
        #expect(SeekChain.level(start: 0, dy: -60, height: 100) == 1)
        #expect(SeekChain.level(start: 0.5, dy: 100, height: 100) == 0)
    }
}
