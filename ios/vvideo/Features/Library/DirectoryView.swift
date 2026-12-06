import SwiftUI

struct DirectoryView: View {
    @State var model: DirectoryModel
    let images: ImageStore
    let cache: AlbumLayoutCache
    let openFolder: (Folder) -> Void
    let openMedia: (Media, MediaSort) -> Void
    @State private var action = UUID()
    @FocusState private var searching: Bool
    @State private var initial = true
    @State private var resume = true
    @State private var info = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 8) {
            TextField("搜索此目录及子目录", text: $model.query).textFieldStyle(.roundedBorder).padding(.horizontal, 12)
                .focused($searching).onSubmit { searching = false }.accessibilityIdentifier("directory.search")
            Picker("媒体类型", selection: $model.kind) {
                Text("全部").tag(nil as MediaKind?)
                Text("视频").tag(MediaKind.video as MediaKind?)
                Text("照片").tag(MediaKind.image as MediaKind?)
            }.pickerStyle(.segmented).padding(.horizontal, 12).onChange(of: model.kind) { reload(false) }
            if model.results?.truncated == true { Text("结果较多，请缩小搜索范围").font(.caption) }
            if let message = model.message { Text(message).font(.callout).accessibilityIdentifier("directory.message") }
            AlbumCollection(
                model: model, images: images, cache: cache, change: model.change,
                openFolder: { folder in
                    model.flush()
                    model.query = ""
                    openFolder(folder)
                }, openMedia: { openMedia($0, model.sort) })
        }.background(LibraryPalette.page).navigationTitle(model.folder.name).navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(!model.query.isEmpty)
            .toolbar {
                if !model.query.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回") { model.query = "" }.accessibilityIdentifier("directory.clearSearch")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("排序字段", selection: $model.sort.field) {
                            Text("拍摄/录制时间").tag(MediaSort.Field.capture)
                            Text("文件修改时间").tag(MediaSort.Field.mtime)
                            Text("文件名").tag(MediaSort.Field.name)
                        }
                        Picker("顺序", selection: $model.sort.ascending) {
                            Text("升序").tag(true)
                            Text("降序").tag(false)
                        }
                        Button("回到开头") { reload(false) }
                        Button("刷新") { reload(true) }
                        Button("文件夹信息") { info = true }
                    } label: {
                        Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                    }.accessibilityLabel("目录菜单").accessibilityIdentifier("directory.menu")
                }
            }
            .task(id: action) {
                let first = initial
                initial = false
                await model.open(resume: resume, initial: first)
            }
            .task(id: model.query) { await model.search() }
            .onChange(of: model.sort) { old, new in if model.healthy && old != new { reload(false) } }
            .onChange(of: scene) { if scene != .active { model.flush() } }
            .onDisappear { model.flush() }
            .sheet(isPresented: $info) {
                NavigationStack {
                    Form {
                        LabeledContent("名称", value: model.folder.name)
                        LabeledContent("目录编号", value: String(model.folder.id))
                        LabeledContent("目录版本", value: String(model.revision))
                    }.navigationTitle("文件夹信息")
                }.presentationDetents([.medium])
            }
    }
    private func reload(_ keep: Bool) {
        resume = keep
        model.message = nil
        action = UUID()
    }
}
