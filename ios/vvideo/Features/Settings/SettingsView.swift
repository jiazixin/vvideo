import SwiftUI

struct SettingsView: View {
    @Binding var theme: String
    let storage: MediaStorage
    let budget: Int
    let resize: (Int) async throws -> Void
    let edit: () -> Void
    var body: some View {
        Form {
            Picker("外观", selection: $theme) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("夜蓝").tag("dark")
            }.accessibilityIdentifier("settings.theme")
            Button("修改连接", action: edit).accessibilityIdentifier("settings.connection")
            NavigationLink {
                StorageView(storage: storage, budget: budget, resize: resize)
            } label: {
                Label("存储用量", systemImage: "internaldrive")
            }.accessibilityIdentifier("settings.storage")
        }.navigationTitle("设置")
    }
}

private struct StorageView: View {
    let storage: MediaStorage
    @State var budget: Int
    let resize: (Int) async throws -> Void
    @State private var video: Int64 = 0
    @State private var images: Int64 = 0
    @State private var low = false
    @State private var busy = false
    @State private var message: String?
    @State private var cleaned = false
    @State private var command = 0
    @State private var clear = false
    var body: some View {
        Form {
            Section {
                HStack {
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 10)
                        Circle().trim(from: 0, to: Double(video) / Double(max(1, images + video))).stroke(
                            .blue, lineWidth: 10)
                        Circle().trim(
                            from: Double(video) / Double(max(1, images + video)), to: images + video > 0 ? 1 : 0
                        ).stroke(.orange, lineWidth: 10)
                    }.rotationEffect(.degrees(-90)).frame(width: 62, height: 62).padding(10).accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text("合计")
                        Text((video + images).formatted(.byteCount(style: .decimal))).font(.title2)
                    }
                }
                LabeledContent("视频", value: video.formatted(.byteCount(style: .decimal)))
                LabeledContent("图片", value: images.formatted(.byteCount(style: .decimal)))
            }
            Picker("缓存上限", selection: $budget) {
                ForEach([1, 5, 10], id: \.self) { value in Text("\(value) GB").tag(value) }
            }.disabled(busy).onChange(of: budget) {
                clear = false
                command += 1
            }
            Button("清理媒体缓存", role: .destructive) {
                clear = true
                command += 1
            }.disabled(busy).accessibilityIdentifier("storage.clear")
            if busy { ProgressView() }
            if low { Text("可用空间不足，已停止预加载") }
            if let message { Text(message).accessibilityIdentifier(cleaned ? "storage.cleared" : "storage.error") }
        }.navigationTitle("存储用量").task {
            while !Task.isCancelled {
                do {
                    low = try await storage.video.lowSpace()
                    try await Task.sleep(for: .seconds(30))
                } catch { return }
            }
        }.task(id: command) {
            cleaned = false
            busy = true
            defer { busy = false }
            do {
                if command > 0 {
                    if clear {
                        try await storage.clear()
                        cleaned = true
                        message = String(localized: "媒体缓存已清理")
                    } else {
                        try await resize(budget)
                        message = nil
                    }
                }
                video = try await storage.video.usage()
                images = Int64(try await storage.images.usage())
                low = try await storage.video.lowSpace()
            } catch {
                if !Task.isCancelled {
                    cleaned = false
                    message = Diagnostic.message(error)
                }
            }
        }
    }
}
