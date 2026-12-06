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
                        ScrollView {
                            if let error = model.error { Text(error).padding() }
                            LazyVGrid(
                                columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading,
                                spacing: 16
                            ) {
                                ForEach(model.libraries) { library in
                                    Button {
                                        model.path.append(library.folder)
                                    } label: {
                                        DirectoryCard(
                                            folder: library.folder, online: library.healthy,
                                            images: model.storage.images, connection: api.connection)
                                    }.buttonStyle(.plain).accessibilityIdentifier("library.\(library.id)")
                                }
                            }.padding(12)
                        }.background(LibraryPalette.page).navigationTitle("媒体库").refreshable { await model.refresh() }
                            .accessibilityIdentifier("library.home")
                            .toolbar {
                                Button {
                                    settings = true
                                } label: {
                                    Image(systemName: "gearshape")
                                }.accessibilityLabel("设置").accessibilityIdentifier("home.settings")
                            }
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
