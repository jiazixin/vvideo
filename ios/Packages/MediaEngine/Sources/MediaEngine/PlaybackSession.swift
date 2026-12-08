#if os(iOS)
    import AVFoundation
    import Libmpv
    import QuartzCore
    import UIKit
    import Synchronization
    import os

    private final class PresentationFlag: Sendable { let value = Mutex(false) }
    private final class VideoMetalLayer: CAMetalLayer {
        private let displayed = PresentationFlag()
        #if targetEnvironment(simulator)
            private let acquisitions = Mutex(0)
        #endif
        var hasPresented: Bool { displayed.value.withLock { $0 } }
        override func nextDrawable() -> (any CAMetalDrawable)? {
            let drawable = super.nextDrawable()
            if !hasPresented {
                #if targetEnvironment(simulator)
                    // Simulator Metal omits presentation callbacks. Wait for the new surface to reuse its pool.
                    if drawable != nil {
                        let recycled = acquisitions.withLock { count in
                            count += 1
                            return count > maximumDrawableCount
                        }
                        if recycled { displayed.value.withLock { $0 = true } }
                    }
                #else
                    drawable?.addPresentedHandler { [displayed] _ in displayed.value.withLock { $0 = true } }
                #endif
            }
            return drawable
        }
    }

    // Ownership transfers exactly once after the main actor detaches the handle.
    // No player property access is possible while the worker destroys it.
    private final class RetiredMPV: @unchecked Sendable {
        let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        @concurrent func destroy() async { mpv_terminate_destroy(handle) }
    }

    private actor MovieAudio {
        private var active = false
        func activate() throws {
            guard !active else { return }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
            active = true
        }
        func release() throws {
            guard active else { return }
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
    }

    /// A single reusable video surface. Every new selection detaches and silences the previous output.
    @MainActor public final class PlaybackSession {
        public let surface = UIView()
        private let audio = MovieAudio()
        private let log = Logger(subsystem: "dev.vvideo.media", category: "playback")
        private var interruption: NSObjectProtocol?
        private let native = AVPlayer()
        private var nativeLayer: AVPlayerLayer?
        private var metal: VideoMetalLayer?
        private var retired: Task<Void, Never>?
        private var decoded = false
        private var nativeFailure = false
        private var failureObserver: NSObjectProtocol?
        private var endObserver: NSObjectProtocol?
        private var generation = UUID()
        private var seekLatch = SeekLatch()
        private var handle: OpaquePointer?
        private var url: URL?
        private var route = PlaybackRoute.native
        private var rate: Double = 1
        public var isMuted: Bool {
            handle == nil ? native.isMuted : property("mute", flag: true) > 0
        }
        public private(set) var isPaused = true
        public private(set) var ready = false
        public private(set) var errorCode: Int32?
        public var buffering: Bool {
            if route == .native { return native.timeControlStatus == .waitingToPlayAtSpecifiedRate }
            return property("paused-for-cache", flag: true) > 0
        }

        public init() {
            surface.backgroundColor = .black
            surface.isUserInteractionEnabled = false
        }

        public func open(url: URL, name: String) async {
            stop()
            let epoch = generation
            await retired?.value
            guard epoch == generation, !Task.isCancelled else { return }
            do {
                try await audio.activate()
            } catch {
                log.error("movie_audio_activation_failed")
            }
            guard epoch == generation, !Task.isCancelled else { return }
            interruption = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] event in
                if let type = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                    type == AVAudioSession.InterruptionType.began.rawValue
                {
                    MainActor.assumeIsolated { if self?.generation == epoch { self?.setPaused(true) } }
                }
            }
            self.url = url
            route = .select(name: name)
            if route == .native {
                let item = AVPlayerItem(url: url)
                item.preferredForwardBufferDuration = 5
                failureObserver = NotificationCenter.default.addObserver(
                    forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.generation == epoch { self?.nativeFailure = true } }
                }
                endObserver = NotificationCenter.default.addObserver(
                    forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.generation == epoch { self?.isPaused = true } }
                }
                native.replaceCurrentItem(with: item)
                let layer = AVPlayerLayer(player: native)
                layer.videoGravity = .resizeAspect
                surface.layer.addSublayer(layer)
                nativeLayer = layer
            } else {
                openMPV(url)
            }
            layout()
            setPaused(false)
        }

        private func openMPV(_ url: URL, start: Double = 0) {
            guard let context = mpv_create() else {
                errorCode = -1
                return
            }
            handle = context
            let layer = VideoMetalLayer()
            layer.contentsScale = surface.traitCollection.displayScale
            surface.layer.addSublayer(layer)
            metal = layer
            layout()
            var address = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
            func check(_ code: Int32) -> Bool {
                if code < 0 {
                    errorCode = code
                    return false
                }
                return true
            }
            guard check(mpv_set_option(context, "wid", MPV_FORMAT_INT64, &address)) else { return }
            for (key, value) in [
                ("mute", native.isMuted ? "yes" : "no"),
                ("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"), ("hwdec", "videotoolbox"),
                ("demuxer-max-bytes", "32MiB"), ("demuxer-max-back-bytes", "4MiB"), ("terminal", "no"),
            ] {
                guard check(mpv_set_option_string(context, key, value)) else { return }
            }
            // Some libmpv builds omit the optional URL hook entirely.
            let disableHook = mpv_set_option_string(context, "ytdl", "no")
            guard disableHook == MPV_ERROR_OPTION_NOT_FOUND.rawValue || check(disableHook) else { return }
            if start > 0, !check(mpv_set_option_string(context, "start", String(start))) { return }
            guard check(mpv_initialize(context)) else { return }
            _ = check(mpv_command_string(context, "loadfile \(url.absoluteString)"))
        }

        public func layout() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            nativeLayer?.frame = surface.bounds
            metal?.frame = surface.bounds
            if let metal, surface.bounds.width > 0, surface.bounds.height > 0 {
                metal.drawableSize = CGSize(
                    width: surface.bounds.width * metal.contentsScale,
                    height: surface.bounds.height * metal.contentsScale)
            }
            CATransaction.commit()
        }

        /// Samples bounded player state while the viewer is visible.
        public func update() {
            if route == .native {
                if let item = native.currentItem, nativeFailure || item.status == .failed || item.error != nil,
                    let fallback = route.fallback, let url
                {
                    let paused = isPaused
                    let resumeAt = seconds
                    seekLatch.reset()
                    if let failureObserver {
                        NotificationCenter.default.removeObserver(failureObserver)
                        self.failureObserver = nil
                    }
                    if let endObserver {
                        NotificationCenter.default.removeObserver(endObserver)
                        self.endObserver = nil
                    }
                    nativeFailure = false
                    decoded = false
                    native.pause()
                    native.replaceCurrentItem(with: nil)
                    nativeLayer?.removeFromSuperlayer()
                    nativeLayer = nil
                    route = fallback
                    ready = false
                    openMPV(url, start: resumeAt)
                    setPaused(paused)
                } else {
                    ready = nativeLayer?.isReadyForDisplay == true
                }
            } else {
                drainMPVEvents()
                if seekLatch.mpvSeekActive {
                    seekLatch.observeMPV(.position(property("time-pos"), seeking: property("seeking", flag: true) != 0))
                }
                if !ready, decoded, metal?.hasPresented == true { ready = property("video-out-params/w") > 0 }
            }
        }

        private func drainMPVEvents() {
            guard let handle else { return }
            while let event = mpv_wait_event(handle, 0), event.pointee.event_id != MPV_EVENT_NONE {
                switch event.pointee.event_id {
                case MPV_EVENT_PLAYBACK_RESTART:
                    decoded = true
                    if seekLatch.mpvSeekActive {
                        seekLatch.observeMPV(.restart(seeking: property("seeking", flag: true) != 0))
                    }
                case MPV_EVENT_END_FILE:
                    seekLatch.observeMPV(.endFile)
                    if let end = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self),
                        end.pointee.reason == MPV_END_FILE_REASON_ERROR
                    {
                        errorCode = end.pointee.error
                    }
                    isPaused = true
                default: break
                }
            }
        }

        private func property(_ name: String, flag: Bool = false) -> Double {
            guard let handle else { return 0 }
            if flag {
                var value: Int32 = 0
                return mpv_get_property(handle, name, MPV_FORMAT_FLAG, &value) >= 0 ? Double(value) : 0
            }
            var value: Double = 0
            return mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0 && value.isFinite ? value : 0
        }

        /// The stream duration discovered by the selected demuxer, in seconds.
        public var duration: Double {
            let value = route == .native ? native.currentItem?.duration.seconds ?? 0 : property("duration")
            return value.isFinite ? max(0, value) : 0
        }

        public var seconds: Double {
            if let target = seekLatch.pendingSeek { return target }
            let time = route == .native ? native.currentTime().seconds : property("time-pos")
            return time.isFinite ? max(0, time) : 0
        }

        public var bufferedSeconds: Double {
            if route == .native {
                return native.currentItem?.loadedTimeRanges.map { CMTimeRangeGetEnd($0.timeRangeValue).seconds }.filter(
                    \.isFinite
                ).max() ?? 0
            }
            return property("time-pos") + property("demuxer-cache-duration")
        }

        public func seek(to seconds: Double) {
            guard seconds.isFinite else { return }
            let duration = self.duration
            let target = max(0, duration > 0 ? min(duration, seconds) : seconds)
            if let handle {
                drainMPVEvents()
                if mpv_command_string(handle, "seek \(target) absolute+exact") >= 0 {
                    seekLatch.begin(to: target, route: .mpv)
                }
            } else {
                guard native.currentItem != nil else { return }
                let epoch = generation
                let token = seekLatch.begin(to: target, route: .native)
                native.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == epoch else { return }
                        self.seekLatch.completeNative(token: token)
                    }
                }
            }
        }

        public func setMuted(_ muted: Bool) {
            if let handle {
                var flag: Int32 = muted ? 1 : 0
                let result = mpv_set_property(handle, "mute", MPV_FORMAT_FLAG, &flag)
                guard result >= 0 else {
                    log.error("mpv_mute_failed code=\(result)")
                    return
                }
            }
            native.isMuted = muted
        }

        public func setRate(_ value: Double) {
            rate = min(3, max(0.5, value))
            if let handle {
                mpv_set_property_string(handle, "speed", String(rate))
            } else if !isPaused {
                native.playImmediately(atRate: Float(rate))
            }
        }

        public func setPaused(_ paused: Bool) {
            isPaused = paused
            if let handle {
                mpv_set_property_string(handle, "pause", paused ? "yes" : "no")
                setRate(rate)
            } else if paused {
                native.pause()
            } else {
                native.playImmediately(atRate: Float(rate))
            }
        }

        /// Relinquishes exclusive movie audio after the viewer has paused and disconnected.
        public func releaseAudio() async {
            await retired?.value
            do { try await audio.release() } catch { log.error("movie_audio_deactivation_failed") }
        }

        public func stop() {
            if let interruption {
                NotificationCenter.default.removeObserver(interruption)
                self.interruption = nil
            }
            generation = UUID()
            seekLatch.reset()
            nativeFailure = false
            decoded = false
            if let failureObserver {
                NotificationCenter.default.removeObserver(failureObserver)
                self.failureObserver = nil
            }
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            native.pause()
            native.replaceCurrentItem(with: nil)
            nativeLayer?.removeFromSuperlayer()
            nativeLayer = nil
            if let handle {
                mpv_set_property_string(handle, "pause", "yes")
                self.handle = nil
                let retiredHandle = RetiredMPV(handle)
                let layer = metal
                retired = Task {
                    await retiredHandle.destroy()
                    withExtendedLifetime(layer) {}
                }
            }
            metal?.removeFromSuperlayer()
            metal = nil
            ready = false
            isPaused = true
            url = nil
            errorCode = nil
        }
    }
#endif
