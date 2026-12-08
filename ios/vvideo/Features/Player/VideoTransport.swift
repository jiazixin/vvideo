import SwiftUI

struct VideoTransport: View {
    let model: ViewerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if model.item.width > 0 && model.item.height > 0 {
                    Text(verbatim: "\(model.item.width) × \(model.item.height)")
                }
                if model.item.sizeBytes > 0 {
                    Text(model.item.sizeBytes.formatted(.byteCount(style: .file)))
                }
                if model.rate != 1 {
                    Text("\(model.rate.formatted())×").padding(.horizontal, 7).padding(.vertical, 3)
                        .glassSurface(Capsule())
                }
            }.font(.caption2).foregroundStyle(.white.opacity(0.86))
                .shadow(color: .black, radius: 3).padding(.horizontal, 8)
            VideoTimeline(model: model)
            HStack {
                Button {
                    model.toggleMute()
                } label: {
                    Image(systemName: model.isMuted ? "speaker.slash" : "speaker.wave.2")
                        .frame(width: 44, height: 44).glassSurface(Circle(), tint: .black.opacity(0.18))
                }
                .accessibilityLabel(model.isMuted ? Text("取消静音") : Text("静音"))
                .accessibilityIdentifier("viewer.mute")
                Spacer()
                HStack(spacing: 0) {
                    Menu {
                        Picker("播放倍速", selection: Binding(get: { model.rate }, set: { model.setRate($0) })) {
                            ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                                Text("\(rate.formatted())×").tag(rate)
                            }
                        }.pickerStyle(.inline)
                        Button("媒体详情", systemImage: "info.circle") { model.detail = true }
                    } label: {
                        Image(systemName: "gearshape").frame(width: 46, height: 44)
                    }.accessibilityLabel("播放倍速")
                    Button(action: rotate) {
                        Image(systemName: "viewfinder").frame(width: 46, height: 44)
                    }.accessibilityLabel("切换方向")
                }.padding(.horizontal, 3).glassSurface(Capsule(), tint: .black.opacity(0.18))
            }.buttonStyle(.plain).font(.title3)
        }
    }

    private func rotate() {
        guard
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: {
                $0.activationState == .foregroundActive
            })
        else { return }
        let landscape = scene.coordinateSpace.bounds.width > scene.coordinateSpace.bounds.height
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .portrait : .landscapeRight))
    }
}

struct VideoTimeline: View {
    let model: ViewerModel
    @GestureState private var fraction: Double?
    var body: some View {
        let duration = model.duration
        let current = min(duration, max(0, model.clock.seconds))
        let position = fraction ?? (duration > 0 ? current / duration : 0)
        let buffered = duration > 0 ? min(1, max(0, model.clock.buffered / duration)) : 0
        let (elapsed, total) = Self.timestamps(elapsed: position * duration, duration: duration)
        HStack(spacing: 8) {
            Text(elapsed)
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.28))
                    Rectangle().fill(.white.opacity(0.4)).frame(width: width * buffered)
                    Rectangle().fill(.white).frame(width: width * position)
                }.frame(height: 4).clipShape(Capsule())
                    .frame(width: width, height: proxy.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($fraction) { value, state, _ in
                                state = Self.scrubFraction(at: value.location.x, width: width)
                            }
                            .onEnded { value in
                                let target = Self.scrubFraction(at: value.location.x, width: width)
                                model.seek(to: target * duration)
                            })
            }.frame(height: 44).allowsHitTesting(duration > 0)
            Text(total)
        }.font(.caption2.weight(.medium).monospacedDigit()).lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 44).glassSurface(Capsule(), tint: .black.opacity(0.18))
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("viewer.timeline")
            .accessibilityLabel("播放进度").accessibilityValue("\(elapsed) / \(total)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.seek(to: current + 5)
                case .decrement: model.seek(to: current - 5)
                @unknown default: break
                }
            }
    }
    static func scrubFraction(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(1, max(0, x / width))
    }

    static func timestamps(elapsed: Double, duration: Double) -> (String, String) {
        func time(_ seconds: Double, hours: Bool) -> String {
            Duration.seconds(max(0, Int(seconds))).formatted(.time(pattern: hours ? .hourMinuteSecond : .minuteSecond))
        }
        let hours = duration >= 3600
        return (time(elapsed, hours: hours), time(duration, hours: hours))
    }
}
