/// Holds the requested time while the backend still exposes its previous playhead.
struct SeekLatch {
    enum MPVEvent {
        case restart(seeking: Bool)
        case endFile
        case position(Double, seeking: Bool)
    }

    private var seekGeneration: UInt64 = 0
    private var pending: (target: Double, route: PlaybackRoute, issuedAt: ContinuousClock.Instant)?
    var pendingSeek: Double? { pending?.target }
    var mpvSeekActive: Bool { pending?.route == .mpv }

    @discardableResult
    mutating func begin(to target: Double, route: PlaybackRoute, at now: ContinuousClock.Instant = .now) -> UInt64 {
        seekGeneration += 1
        pending = (target, route, now)
        return seekGeneration
    }

    mutating func reset() {
        seekGeneration += 1
        pending = nil
    }

    mutating func completeNative(token: UInt64) {
        if token == seekGeneration { pending = nil }
    }

    mutating func observeMPV(_ event: MPVEvent, at now: ContinuousClock.Instant = .now) {
        guard let pending, pending.route == .mpv else { return }
        switch event {
        case .endFile: break
        case .restart(let seeking):
            guard !seeking else { return }
        case .position(let seconds, let seeking):
            guard !seeking, abs(seconds - pending.target) <= 0.35 || now - pending.issuedAt >= .milliseconds(1500)
            else { return }
        }
        self.pending = nil
    }
}
