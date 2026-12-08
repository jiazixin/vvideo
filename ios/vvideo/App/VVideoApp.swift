import SwiftUI

@main struct VVideoApp: App {
    @State private var model: AppModel
    init() {
        #if DEBUG
            if let suite = ProcessInfo.processInfo.environment["VVIDEO_UI_SUITE"], UUID(uuidString: suite) != nil,
                let defaults = UserDefaults(suiteName: suite)
            {
                let root = URL.temporaryDirectory.appending(path: suite)
                _model = State(
                    initialValue: AppModel(
                        defaults: defaults, root: root, bookmarksURL: root.appending(path: "browse.sqlite")))
                return
            }
        #endif
        _model = State(initialValue: AppModel())
    }
    @State private var settings = false
    @State private var viewer: ViewerRoute?
    private struct ViewerRoute: Identifiable {
        let id = UUID()
        let model: ViewerModel
    }
    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $model.path) {
                Group {
                    if let api = model.api {
                        LibraryHomeView(model: model, connection: api.connection, settings: $settings)
                    } else {
                        connection
                    }
                }.navigationDestination(for: Folder.self) { folder in
                    if let api = model.api {
                        DirectoryView(
                            model: DirectoryModel(
                                api: api, folder: folder, bookmarks: model.bookmarks, offsets: model.offsets,
                                defaults: model.defaults), images: model.storage.images, cache: model.layout,
                            openFolder: { model.path.append($0) },
                            openMedia: { item, sort in
                                viewer = ViewerRoute(
                                    model: ViewerModel(
                                        item: item, sort: sort, api: api, storage: model.storage,
                                        hints: model.capabilities.contains("index_hints")))
                            }
                        ).id("\(api.connection.origin.absoluteString)-\(folder.id)")
                    }
                }
            }.sheet(isPresented: $settings) {
                NavigationStack {
                    SettingsView(
                        theme: $model.theme, storage: model.storage, budget: model.budget, resize: model.setBudget
                    ) { model.editing = true }
                    .navigationDestination(isPresented: $model.editing) { connection }
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } } }
                }
            }.fullScreenCover(item: $viewer) { route in ViewerScreen(model: route.model) }
                .preferredColorScheme(model.theme == "system" ? nil : model.theme == "light" ? .light : .dark).tint(
                    LibraryPalette.accent
                )
                .task { await model.bootstrap() }
        }
    }
    private var connection: some View {
        ConnectionView(form: $model.form, busy: model.busy, error: model.error) {
            await model.connect()
            if model.error == nil { settings = false }
        }
    }
}
