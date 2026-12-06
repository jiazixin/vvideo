import Foundation
import Testing

@testable import vvideo

@MainActor struct StorageTests {
    @Test func clearingPreservesBookmarksAndBudget() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MediaStorage(root: root.appending(path: "Caches"), gb: 5)
        let bookmarks = BookmarkStore(url: root.appending(path: "Support/bookmarks.sqlite"))
        let folder = Folder(id: 1, libraryID: "lib", parentID: nil, name: "video", revision: 2, coverVersion: nil)
        let mark = Bookmark(sort: MediaSort(), anchor: "movie")
        try await bookmarks.write(mark, server: "server", folder: folder)
        try await store.resize(gb: 1)
        try await store.clear()
        #expect(try await store.video.usage() == 0)
        #expect(try await store.images.usage() == 0)
        #expect(try await bookmarks.read(server: "server", folder: folder) == mark)
        #expect(store.player.isPaused)
    }
    @Test func invalidConnectionRemainsEditable() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(defaults: defaults)
        model.form.host = "invalid/path"
        await model.connect()
        #expect(model.api == nil && !model.busy && model.error != nil)
        #expect(model.form.host == "invalid/path")
    }
}
