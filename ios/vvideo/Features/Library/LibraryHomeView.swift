import MediaEngine
import SwiftUI

nonisolated enum LibraryFilter: CaseIterable {
    case all, online, offline

    func libraries(in entries: [LibraryEntry], matching input: String) -> [LibraryEntry] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            (self == .all || entry.healthy == (self == .online))
                && (query.isEmpty || entry.name.localizedCaseInsensitiveContains(query))
        }
    }
}

struct LibraryHomeView: View {
    let model: AppModel
    let connection: ServerConnection
    @Binding var settings: Bool
    @State private var filter = LibraryFilter.all
    @State private var query = ""
    @State private var showSearch = false
    @FocusState private var searchFocused: Bool
    @State private var usage: Int64?
    @State private var cacheError: String?
    @State private var refreshRequest = 0
    @State private var refreshTask: Task<Void, Never>?
    @State private var refreshing = false
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("媒体库").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        counts
                        cacheChip
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        counts
                        cacheChip
                    }
                }
                if let error = model.error ?? cacheError {
                    Label {
                        Text(error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LibraryPalette.offline)
                    }
                    .font(.callout).padding(.horizontal, 14).padding(.vertical, 9)
                    .glassSurface(RoundedRectangle(cornerRadius: 18), tint: .orange.opacity(0.09))
                }
                let visible = filter.libraries(in: model.libraries, matching: query)
                if visible.isEmpty {
                    Text("没有匹配的媒体库").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 48)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 15), GridItem(.flexible())],
                        alignment: .leading, spacing: 22
                    ) {
                        ForEach(visible) { library in
                            Button {
                                model.path.append(library.folder)
                            } label: {
                                DirectoryCard(
                                    folder: library.folder, online: library.healthy, stacked: true,
                                    images: model.storage.images, connection: connection)
                            }.buttonStyle(.plain).accessibilityIdentifier("library.\(library.id)")
                        }
                    }.padding(.top, 6)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 16)
        }
        .accessibilityIdentifier("library.home")
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh() }
        .safeAreaInset(edge: .bottom, spacing: 8) { dock }
        .background { LibraryAmbientBackground() }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: settings) { if !settings { await readUsage() } }
        .onDisappear { refreshTask?.cancel() }
    }

    private var counts: some View {
        let online = model.libraries.count(where: \.healthy)
        return HStack(spacing: 6) {
            chip {
                Circle().fill(.green).frame(width: 6, height: 6)
                Text("\(online) 在线")
            }
            chip {
                Circle().fill(.orange).frame(width: 6, height: 6)
                Text("\(model.libraries.count - online) 离线")
            }
        }
    }
    private var cacheChip: some View {
        chip {
            let used =
                usage.map { (Double($0) / 1_000_000_000).formatted(.number.precision(.fractionLength(0...2))) } ?? "—"
            Text("缓存 \(used) / \(model.budget) GB")
        }
    }
    private func chip(@ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 5, content: content).font(.caption.weight(.medium)).monospacedDigit()
            .fixedSize().padding(.horizontal, 9).padding(.vertical, 5)
            .glassSurface(Capsule(), tint: LibraryPalette.surface.opacity(0.34))
    }
    private var dock: some View {
        VStack(spacing: 8) {
            if showSearch {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("筛选媒体库名称...", text: $query).focused($searchFocused)
                        .submitLabel(.done).onSubmit { searchFocused = false }
                        .accessibilityIdentifier("home.query")
                    Button("完成") { toggleSearch() }
                }.padding(.horizontal, 16).frame(minHeight: 48)
                    .glassSurface(
                        RoundedRectangle(cornerRadius: 20), tint: LibraryPalette.surface.opacity(0.48), shadow: 8
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear { searchFocused = true }
            }
            HStack(spacing: 2) {
                Button(action: toggleSearch) {
                    dockIcon("magnifyingglass").background(
                        showSearch ? LibraryPalette.accent.opacity(0.24) : .clear, in: Circle())
                }.accessibilityLabel("筛选媒体库").accessibilityIdentifier("home.search")
                ForEach(LibraryFilter.allCases, id: \.self) { tab in
                    Button {
                        withAnimation(motion) { filter = tab }
                    } label: {
                        Group {
                            switch tab {
                            case .all: Text("全部")
                            case .online: Text("在线")
                            case .offline: Text("离线")
                            }
                        }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                if filter == tab {
                                    Capsule().fill(.secondary.opacity(0.20)).matchedGeometryEffect(
                                        id: "filter", in: highlight)
                                }
                            }.contentShape(Capsule())
                    }.accessibilityAddTraits(filter == tab ? .isSelected : [])
                }
                Button {
                    refreshRequest += 1
                    refreshTask = Task { await refresh() }
                } label: {
                    dockIcon("arrow.clockwise").rotationEffect(
                        .degrees(reduceMotion ? 0 : Double(refreshRequest) * 360)
                    )
                    .animation(motion, value: refreshRequest)
                }.disabled(refreshing).accessibilityLabel("刷新")
                Button {
                    settings = true
                } label: {
                    dockIcon("gearshape")
                }
                .accessibilityLabel("设置").accessibilityIdentifier("home.settings")
            }.buttonStyle(.plain).padding(5)
                .glassSurface(Capsule(), tint: LibraryPalette.surface.opacity(0.52), shadow: 10)
        }.frame(maxWidth: 540).padding(.horizontal, 16).padding(.vertical, 6)
    }
    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.32) }
    private func dockIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(Circle())
    }
    private func toggleSearch() {
        withAnimation(motion) {
            showSearch.toggle()
            if !showSearch {
                searchFocused = false
                query = ""
            }
        }
    }
    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await model.refresh()
        await readUsage()
    }
    private func readUsage() async {
        do {
            async let video = model.storage.video.usage()
            async let images = model.storage.images.usage()
            let bytes = try await video + Int64(images)
            try Task.checkCancellation()
            usage = bytes
            cacheError = nil
        } catch {
            if !Task.isCancelled {
                usage = nil
                cacheError = Diagnostic.message(error)
            }
        }
    }
}
