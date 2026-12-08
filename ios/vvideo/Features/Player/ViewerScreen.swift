import SwiftUI

struct ViewerScreen: View {
    @State var model: ViewerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var exitSnapshot = ViewerExitSnapshot()
    @State private var retry = 0
    @State private var suspended = false
    @Environment(\.verticalSizeClass) private var verticalSize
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
            if model.controls && model.isVideo && model.message == nil && model.heldRate == nil {
                ViewerPlaybackButtons(model: model).frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
            }
            VStack(spacing: 10) {
                if model.controls || model.heldRate != nil { header }
                if let rate = model.heldRate {
                    VStack(spacing: 10) {
                        HStack(spacing: 5) {
                            Text("\(rate.formatted())×")
                            Image(systemName: "forward.fill").font(.caption).accessibilityHidden(true)
                        }.font(.headline.monospacedDigit())
                        Text("向侧边滑动即可调整速度").font(.subheadline)
                        Image(systemName: "hand.draw").font(.title)
                            .overlay(alignment: .top) {
                                Image(systemName: "arrow.left.and.right").font(.caption2).offset(y: -4)
                            }.accessibilityHidden(true)
                    }.padding(.top, 6).shadow(color: .black, radius: 3).allowsHitTesting(false)
                } else if let feedback = model.feedback {
                    feedbackPill(feedback)
                }
                Spacer(minLength: 0)
                if model.controls && model.isVideo && (model.heldRate == nil || verticalSize != .compact) {
                    VideoTransport(model: model).id(model.item.id)
                }
            }.padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
            if let message = model.message {
                VStack(spacing: 12) {
                    Text(message).multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("重试") { retry += 1 }
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .glassSurface(Capsule(), tint: .white.opacity(0.12))
                        Button("查看详情") { model.detail = true }
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .glassSurface(Capsule(), tint: .black.opacity(0.24))
                    }.buttonStyle(.plain).font(.callout.weight(.semibold))
                }.padding(18)
                    .glassSurface(
                        RoundedRectangle(cornerRadius: 20, style: .continuous), tint: .black.opacity(0.42), shadow: 10
                    )
                    .padding(.horizontal, 28)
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
    private var header: some View {
        HStack(spacing: 12) {
            Button {
                exitSnapshot.freeze()
                model.stop()
                dismiss()
            } label: {
                Image(systemName: "chevron.backward").font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44).glassSurface(Circle(), tint: .black.opacity(0.18))
            }.accessibilityLabel("返回").accessibilityIdentifier("viewer.back")
            Spacer(minLength: 0)
            VStack(spacing: 1) {
                Text(model.item.name).font(.headline).lineLimit(1).accessibilityIdentifier("viewer.filename")
                Text(model.item.effectiveAt.formatted(date: .numeric, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.padding(.horizontal, 14).frame(minHeight: 44)
                .containerRelativeFrame(.horizontal) { width, _ in min(390, width * 0.60, max(0, width - 148)) }
                .glassSurface(Capsule(), tint: .black.opacity(0.18))
            Spacer(minLength: 0)
            Button {
                model.detail = true
            } label: {
                Image(systemName: "ellipsis").font(.title3.weight(.bold))
                    .frame(width: 44, height: 44).glassSurface(Circle(), tint: .black.opacity(0.18))
            }.accessibilityLabel("媒体详情").accessibilityIdentifier("viewer.details")
        }.buttonStyle(.plain).padding(.horizontal, 4)
    }

    private func feedbackPill(_ feedback: ViewerFeedback) -> some View {
        Group {
            switch feedback {
            case .level(let brightness, let percent):
                Label {
                    Text("\(percent)%")
                } icon: {
                    Image(systemName: brightness ? "sun.max.fill" : "speaker.wave.2.fill")
                }
            case .skip(let seconds):
                Label {
                    Text("\(seconds.formatted(.number.sign(strategy: .always()))) 秒")
                } icon: {
                    Image(systemName: seconds > 0 ? "goforward.15" : "gobackward.15")
                }
            }
        }.font(.callout.bold().monospacedDigit()).padding(.horizontal, 14).padding(.vertical, 7)
            .glassSurface(Capsule(), tint: .black.opacity(0.2)).allowsHitTesting(false)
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
private struct ViewerPlaybackButtons: View {
    let model: ViewerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pauseProgress: Double
    @State private var backPulse = 0
    @State private var forwardPulse = 0

    init(model: ViewerModel) {
        self.model = model
        _pauseProgress = State(initialValue: model.clock.paused ? 0 : 1)
    }

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: 26) { buttons(usesNativeGlass: true) }
            } else {
                buttons(usesNativeGlass: false)
            }
        }
        .onChange(of: model.clock.paused) { _, paused in
            let target = paused ? 0.0 : 1.0
            if reduceMotion {
                pauseProgress = target
            } else {
                withAnimation(.spring(duration: 0.34, bounce: 0.14)) {
                    pauseProgress = target
                }
            }
        }
        .onChange(of: model.item.id) { _, _ in
            pauseProgress = model.clock.paused ? 0 : 1
        }
    }

    private func buttons(usesNativeGlass: Bool) -> some View {
        let reduced = reduceMotion
        return HStack(spacing: 26) {
            Button {
                backPulse += 1
                model.skip(forward: false, chain: false)
            } label: {
                orb(size: 60) {
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 60 * 0.46, weight: .medium))
                        .keyframeAnimator(initialValue: 0.0, trigger: backPulse) { content, angle in
                            content.rotationEffect(.degrees(reduced ? 0 : angle))
                        } keyframes: { _ in
                            KeyframeTrack {
                                CubicKeyframe(-42, duration: 0.13)
                                SpringKeyframe(0, duration: 0.28, spring: .bouncy(duration: 0.28, extraBounce: 0.12))
                            }
                        }
                }
            }
            .accessibilityLabel("后退 15 秒")
            Button {
                model.storage.player.setPaused(!model.storage.player.isPaused)
                model.sample()
            } label: {
                orb(size: 82) {
                    PlayPauseGlyph(progress: pauseProgress)
                        .fill(.white)
                        .frame(width: 82 * 0.46, height: 82 * 0.46)
                }
            }
            .accessibilityLabel("播放或暂停").accessibilityIdentifier("viewer.play")
            Button {
                forwardPulse += 1
                model.skip(forward: true, chain: false)
            } label: {
                orb(size: 60) {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 60 * 0.46, weight: .medium))
                        .keyframeAnimator(initialValue: 0.0, trigger: forwardPulse) { content, angle in
                            content.rotationEffect(.degrees(reduced ? 0 : angle))
                        } keyframes: { _ in
                            KeyframeTrack {
                                CubicKeyframe(42, duration: 0.13)
                                SpringKeyframe(0, duration: 0.28, spring: .bouncy(duration: 0.28, extraBounce: 0.12))
                            }
                        }
                }
            }
            .accessibilityLabel("前进 15 秒")
        }.buttonStyle(LiquidOrbButtonStyle(usesNativeGlass: usesNativeGlass, reduceMotion: reduced))
    }

    private func orb<Content: View>(size: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        let glyph = content()
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.32), radius: 2, y: 1)
            .frame(width: size, height: size)
        return Group {
            if #available(iOS 26.0, *) {
                glyph.glassEffect(.clear.interactive(), in: Circle())
            } else {
                glyph.background { LegacyLensGlassOrb() }
            }
        }.contentShape(Circle())
    }
}

private struct LiquidOrbButtonStyle: ButtonStyle {
    let usesNativeGlass: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        if usesNativeGlass {
            configuration.label
        } else {
            configuration.label
                .overlay {
                    Circle()
                        .fill(
                            .linearGradient(
                                colors: [.white.opacity(0.10), .clear, .clear], startPoint: .topLeading,
                                endPoint: .bottomTrailing)
                        )
                        .opacity(configuration.isPressed ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: configuration.isPressed)
        }
    }
}
