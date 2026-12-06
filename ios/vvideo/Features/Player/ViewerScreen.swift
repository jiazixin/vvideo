import SwiftUI

struct ViewerScreen: View {
    @State var model: ViewerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var exitSnapshot = ViewerExitSnapshot()
    @State private var retry = 0
    @State private var suspended = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ViewerPager(
                model: model, exitSnapshot: exitSnapshot, refresh: model.refresh, ready: model.ready,
                windowIDs: model.pageIDs
            )
            .ignoresSafeArea()
            .accessibilityIdentifier(
                "viewer.pager")
            if model.controls {
                VStack {
                    HStack {
                        Button {
                            exitSnapshot.freeze()
                            model.stop()
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .accessibilityLabel("返回").accessibilityIdentifier("viewer.back")
                        VStack(alignment: .leading) {
                            Text(model.item.name).lineLimit(1).accessibilityIdentifier("viewer.filename")
                            Text(model.item.effectiveAt.formatted()).font(.caption)
                        }
                        Spacer()
                        Button {
                            model.detail = true
                        } label: {
                            Image(systemName: "info.circle")
                        }.accessibilityLabel("媒体详情").accessibilityIdentifier("viewer.details")
                    }.padding().background(.black.opacity(0.55))
                    Spacer()
                    if model.isVideo { VideoTransport(model: model) }
                }
                if model.isVideo && model.message == nil {
                    HStack(spacing: 36) {
                        Button {
                            model.skip(forward: false, chain: false)
                        } label: {
                            Image(systemName: "gobackward.15")
                        }.accessibilityLabel("后退 15 秒")
                        Button {
                            model.storage.player.setPaused(!model.storage.player.isPaused)
                            model.sample()
                        } label: {
                            Image(systemName: model.clock.paused ? "play.fill" : "pause.fill")
                        }.accessibilityLabel("播放或暂停").accessibilityIdentifier("viewer.play")
                        Button {
                            model.skip(forward: true, chain: false)
                        } label: {
                            Image(systemName: "goforward.15")
                        }.accessibilityLabel("前进 15 秒")
                    }.font(.title).padding().background(.black.opacity(0.4), in: Capsule())
                }
            }
            if let text = model.feedback {
                VStack {
                    Text(text).padding(8).background(.black.opacity(0.75), in: Capsule())
                    Spacer()
                }.padding(.top, 64).allowsHitTesting(false)
            }
            if let message = model.message {
                VStack {
                    Text(message)
                    HStack {
                        Button("重试") { retry += 1 }
                        Button("查看详情") { model.detail = true }
                    }
                }.padding().background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
            }
        }.preferredColorScheme(.dark).foregroundStyle(.white).tint(.white)
            .sheet(isPresented: $model.detail) { details }
            .task { await model.start() }
            .task(id: retry) { if retry > 0 { await model.retry() } }
            .task(id: phase) {
                if phase != .active {
                    suspended = true
                    model.stop()
                    return
                }
                if suspended {
                    suspended = false
                    model.select(model.item)
                }
                while !Task.isCancelled {
                    model.sample()
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
            .onDisappear { model.stop() }
    }
    private var details: some View {
        NavigationStack {
            Form {
                LabeledContent("文件名", value: model.item.name)
                LabeledContent("分辨率", value: "\(model.item.width) × \(model.item.height)")
                LabeledContent("大小", value: model.item.sizeBytes.formatted(.byteCount(style: .file)))
                if model.isVideo {
                    LabeledContent(
                        "时长", value: Duration.seconds(model.duration).formatted(.time(pattern: .minuteSecond)))
                }
                LabeledContent("有效时间", value: model.item.effectiveAt.formatted())
                LabeledContent("修改时间", value: model.item.modifiedAt.formatted())
                LabeledContent("拍摄时间来源", value: model.item.capturedSource ?? String(localized: "回退文件修改时间"))
                if let raw = model.item.capturedRaw { LabeledContent("原始拍摄时间", value: raw) }
                LabeledContent("处理状态", value: model.item.status)
            }.accessibilityIdentifier("detail.form").navigationTitle("媒体详情")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { model.detail = false }.accessibilityIdentifier("detail.close")
                    }
                }
        }.presentationDetents([.medium, .large]).preferredColorScheme(.dark)
    }
}
private struct VideoTransport: View {
    let model: ViewerModel
    @State private var drag: Double?
    @State private var landscape = false
    var body: some View {
        VStack {
            ZStack {
                ProgressView(value: min(model.clock.buffered, model.duration), total: max(1, model.duration)).tint(
                    .white.opacity(0.45))
                Slider(
                    value: Binding(get: { drag ?? min(model.duration, model.clock.seconds) }, set: { drag = $0 }),
                    in: 0...max(1, model.duration),
                    onEditingChanged: { editing in
                        if !editing, let value = drag {
                            model.storage.player.seek(to: value)
                            drag = nil
                        }
                    }
                ).accessibilityLabel("播放进度")
            }
            HStack {
                Text(Duration.seconds(drag ?? model.clock.seconds).formatted(.time(pattern: .minuteSecond)))
                Text("/")
                Text(Duration.seconds(model.duration).formatted(.time(pattern: .minuteSecond)))
                Spacer()
                Menu {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button("\(rate.formatted())×") {
                            model.rate = rate
                            model.storage.player.setRate(rate)
                        }
                    }
                } label: {
                    Text("\(model.rate.formatted())×")
                }.accessibilityLabel("播放倍速")
                Button {
                    landscape.toggle()
                    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
                        $0.activationState == .foregroundActive
                    }
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait))
                } label: {
                    Image(systemName: "rectangle.landscape.rotate")
                }.accessibilityLabel("切换方向")
            }.font(.callout.monospacedDigit())
        }.padding().background(.black.opacity(0.55))
    }
}
