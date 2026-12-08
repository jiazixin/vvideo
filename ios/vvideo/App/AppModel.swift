import Foundation
import MediaEngine
import Observation

@Observable final class AppModel {
    var form = ConnectionForm()
    private(set) var api: LibraryAPI?
    private(set) var libraries: [LibraryEntry] = []
    private(set) var capabilities: Set<String> = []
    var path: [Folder] = []
    var editing = false
    var busy = false
    var error: String?
    var theme: String { didSet { defaults.set(theme, forKey: PreferenceKey.theme) } }
    private(set) var budget: Int
    let storage: MediaStorage
    let bookmarks: BookmarkStore
    let layout = AlbumLayoutCache()
    private(set) var offsets = FolderOffsets()
    private let tokens = TokenStore()
    let defaults: UserDefaults
    private let transport: (URL, String) -> ServerConnection
    init(
        defaults: UserDefaults = .standard, root: URL = .cachesDirectory,
        bookmarksURL: URL = URL.applicationSupportDirectory.appending(path: "browse.sqlite"),
        transport: @escaping (URL, String) -> ServerConnection = { ServerConnection(origin: $0, token: $1) }
    ) {
        self.defaults = defaults
        self.transport = transport
        theme = defaults.string(forKey: PreferenceKey.theme) ?? "dark"
        let stored = defaults.integer(forKey: PreferenceKey.cacheGB)
        let gb = [1, 5, 10].contains(stored) ? stored : 5
        budget = gb
        storage = MediaStorage(root: root, gb: gb)
        bookmarks = BookmarkStore(url: bookmarksURL)
    }
    func bootstrap() async {
        guard let origin = defaults.url(forKey: PreferenceKey.server) else { return }
        form.scheme = origin.scheme ?? "http"
        form.host = origin.host() ?? ""
        form.port = origin.port.map(String.init) ?? ""
        do {
            form.token = try await tokens.read(origin.absoluteString)
            await connect(remember: false)
        } catch { self.error = Diagnostic.message(error) }
    }
    func connect(remember: Bool = true) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let form = form
            let origin = try form.address()
            try form.validateToken()
            let api = LibraryAPI(connection: transport(origin, form.token))
            let info: ServerInfo = try await api.get(["info"])
            guard !info.version.isEmpty,
                Set(["search", "directory_covers", "thumbnails", "index_hints"]).isSubset(of: info.capabilities)
            else { throw SettingsError.incompatible }
            let list: Listing<LibraryEntry> = try await api.get(["libraries"])
            try Task.checkCancellation()
            if remember {
                try await tokens.save(form.token, for: origin.absoluteString)
                defaults.set(origin, forKey: PreferenceKey.server)
            }
            await storage.connect(api.connection)
            offsets = FolderOffsets()
            path = []
            self.api = api
            libraries = list.items
            capabilities = info.capabilities
            editing = false
            if let last = (defaults.object(forKey: PreferenceKey.lastFolder(origin.absoluteString)) as? NSNumber)?
                .int64Value
            {
                do {
                    let parents: Listing<Folder> = try await api.get(["directories", String(last), "path"])
                    if parents.items.last?.id == last, parents.items.count <= 1024 { path = parents.items }
                } catch let failure as ServiceError where failure.code == "not_found" {
                    error = String(localized: "上次目录已不存在，请选择媒体库")
                } catch { if !Task.isCancelled { self.error = Diagnostic.message(error) } }
            }
        } catch { if !Task.isCancelled { self.error = Diagnostic.message(error) } }
    }
    func refresh() async {
        guard let api else { return }
        do {
            let list: Listing<LibraryEntry> = try await api.get(["libraries"])
            guard !Task.isCancelled, self.api?.connection === api.connection else { return }
            libraries = list.items
            error = nil
        } catch {
            if !Task.isCancelled, self.api?.connection === api.connection { self.error = Diagnostic.message(error) }
        }
    }
    func setBudget(_ gb: Int) async throws {
        try await storage.resize(gb: gb)
        budget = gb
        defaults.set(gb, forKey: PreferenceKey.cacheGB)
    }
}
