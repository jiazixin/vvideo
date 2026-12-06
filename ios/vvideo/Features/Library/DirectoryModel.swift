import Foundation
import MediaEngine
import OSLog
import Observation

@Observable final class DirectoryModel {
    let api: LibraryAPI
    let folder: Folder
    let bookmarks: BookmarkStore
    let offsets: FolderOffsets
    let defaults: UserDefaults
    var sort = MediaSort()
    var kind: MediaKind?
    private(set) var media = PageWindow<Media>()
    private(set) var children = PageWindow<Folder>()
    private(set) var healthy = false
    private(set) var revision: Int64 = 0
    private(set) var change = UUID()
    private(set) var restorePosition: ListPosition?
    private(set) var restoreSerial = UUID()
    private var visibleAnchor: String?
    var message: String?
    var query = ""
    var results: FolderSearch?
    private var active = UUID()
    private var paging = false
    private var latest: Bookmark?
    private var lastSave = Date.distantPast
    private var saved: Task<Void, Never>?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vvideo", category: "bookmark")
    init(
        api: LibraryAPI, folder: Folder, bookmarks: BookmarkStore, offsets: FolderOffsets,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.api = api
        self.folder = folder
        self.bookmarks = bookmarks
        self.offsets = offsets
    }
    private var server: String { api.connection.origin.absoluteString }
    func open(resume: Bool, initial: Bool = false, relocate: String? = nil) async {
        let id = UUID()
        active = id
        paging = true
        healthy = false
        message = nil
        defer { if active == id { paging = false } }
        do {
            let stored = initial ? try await bookmarks.read(server: server, folder: folder) : latest
            guard active == id else { return }
            if initial { sort = stored?.sort ?? MediaSort() }
            var anchor = resume && kind == nil && stored?.sort == sort ? stored : nil
            if let relocate {
                if anchor == nil { anchor = Bookmark(sort: sort) }
                anchor?.anchor = relocate
            }
            async let directoryPage = api.children(folder: folder.id)
            let page = try await api.restore(folder: folder.id, bookmark: anchor, sort: sort, kind: kind)
            let directories = try await directoryPage
            try Task.checkCancellation()
            guard active == id else { return }
            children.reset(directories, fromStart: true)
            media.reset(page, fromStart: anchor?.anchor == nil)
            revision = page.directory?.revision ?? folder.revision
            healthy = page.healthy == true
            if healthy {
                if kind == nil { latest = anchor ?? Bookmark(sort: sort) }
                defaults.set(folder.id, forKey: PreferenceKey.lastFolder(server))
            } else {
                message = String(localized: "媒体库离线，已保留浏览位置")
            }
            restorePosition = resume ? offsets.get(folder) : nil
            if restorePosition == nil, let anchor, let mediaID = page.anchor ?? anchor.anchor {
                restorePosition = ListPosition(row: "m" + mediaID, offset: anchor.offset, width: anchor.width)
            }
            if healthy, anchor?.anchor != nil, page.anchorFound != true {
                message = String(localized: "原位置已变化，已定位到附近内容")
            }
            restoreSerial = UUID()
            change = UUID()
            if !resume {
                offsets.set(nil, for: folder)
                flush()
            }
        } catch { if active == id && !Task.isCancelled { message = Diagnostic.message(error) } }
    }
    func page(before: Bool, folders: Bool) async {
        guard !paging, query.isEmpty else { return }
        let cursor = folders ? (before ? children.previous : children.next) : (before ? media.previous : media.next)
        guard let cursor else { return }
        let id = active
        paging = true
        defer { if active == id { paging = false } }
        do {
            if folders {
                let page = try await api.children(folder: folder.id, cursor: cursor, previous: before)
                guard active == id else { return }
                children.add(page, before: before)
            } else {
                let page = try await api.mediaPage(
                    folder: folder.id, sort: sort, kind: kind, cursor: cursor, previous: before)
                guard active == id else { return }
                guard page.healthy == true else {
                    healthy = false
                    message = String(localized: "媒体库离线，已保留浏览位置")
                    return
                }
                if page.directory?.revision != revision {
                    await open(resume: true, relocate: visibleAnchor)
                    return
                }
                media.add(page, before: before)
            }
            change = UUID()
        } catch let error as ServiceError where error.code == "revision_changed" {
            if active == id { await open(resume: true, relocate: visibleAnchor) }
        } catch { if !Task.isCancelled && active == id { message = Diagnostic.message(error) } }
    }
    func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        results = nil
        change = UUID()
        guard !q.isEmpty else { return }
        guard q.count <= 100 else {
            message = String(localized: "搜索词最多 100 个字符")
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let value: FolderSearch = try await api.get(["directories", String(folder.id), "search"], ["q": q])
            try Task.checkCancellation()
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
            results = value
            change = UUID()
        } catch { if !Task.isCancelled { message = Diagnostic.message(error) } }
    }

    func record(_ pos: ListPosition, item: Media?, neighbor: String?, index: Int) {
        guard healthy, !paging, query.isEmpty else { return }
        visibleAnchor = item?.id
        offsets.set(pos, for: folder)
        guard kind == nil else { return }
        do {
            let same = latest?.anchor == item?.id && latest?.sort == sort && latest?.revision == revision
            let fallback =
                same ? latest?.fallback : try item.map { try Bookmark.cursor(for: $0, revision: revision, sort: sort) }
            latest = Bookmark(
                sort: sort, anchor: item?.id, neighbor: neighbor,
                fallback: fallback,
                offset: pos.offset, width: pos.width, groupIndex: index, revision: revision)
            if Date().timeIntervalSince(lastSave) > 0.8 { flush() }
        } catch { logger.error("bookmark_encode_failed") }
    }
    func flush() {
        guard healthy, kind == nil, query.isEmpty, let latest else { return }
        lastSave = Date()
        let previous = saved
        saved = Task { [bookmarks, folder, server, logger] in
            await previous?.value
            do { try await bookmarks.write(latest, server: server, folder: folder) } catch {
                logger.error("bookmark_write_failed")
            }
        }
    }
}
