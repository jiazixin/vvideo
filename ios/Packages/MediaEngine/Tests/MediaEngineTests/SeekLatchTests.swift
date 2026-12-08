import Testing

@testable import MediaEngine

struct SeekLatchTests {
    @Test func onlyLatestNativeCompletionReleasesTarget() {
        var latch = SeekLatch()
        let first = latch.begin(to: 10, route: .native)
        #expect(latch.pendingSeek == 10)
        let second = latch.begin(to: 40, route: .native)
        latch.completeNative(token: first)
        #expect(latch.pendingSeek == 40)
        latch.completeNative(token: second)
        #expect(latch.pendingSeek == nil)
    }

    @Test func resetDiscardsPendingSeekAndInvalidatesItsCompletion() {
        var latch = SeekLatch()
        let old = latch.begin(to: 12, route: .native)
        latch.reset()
        #expect(latch.pendingSeek == nil)
        latch.begin(to: 25, route: .mpv)
        latch.completeNative(token: old)
        #expect(latch.pendingSeek == 25)
        latch.reset()
        #expect(!latch.mpvSeekActive)
    }

    @Test func mpvRestartAndEndFile() {
        var latch = SeekLatch()
        latch.begin(to: 40, route: .mpv)
        latch.observeMPV(.restart(seeking: true))
        #expect(latch.pendingSeek == 40)
        latch.observeMPV(.restart(seeking: false))
        #expect(latch.pendingSeek == nil && !latch.mpvSeekActive)
        latch.begin(to: 20, route: .mpv)
        latch.observeMPV(.endFile)
        #expect(latch.pendingSeek == nil && !latch.mpvSeekActive)
    }

    @Test func mpvReleasesOnlyWhenIdleAndNearTargetOrTimedOut() {
        let start = ContinuousClock.now
        var latch = SeekLatch()
        latch.begin(to: 40, route: .mpv, at: start)
        latch.observeMPV(.position(39.64, seeking: false), at: start)
        #expect(latch.pendingSeek == 40)
        latch.observeMPV(.position(39.66, seeking: false), at: start)
        #expect(latch.pendingSeek == nil)

        latch.begin(to: 80, route: .mpv, at: start)
        latch.observeMPV(.position(0, seeking: false), at: start + .milliseconds(1499))
        #expect(latch.pendingSeek == 80)
        latch.observeMPV(.position(80, seeking: true), at: start + .seconds(2))
        #expect(latch.pendingSeek == 80)
        latch.observeMPV(.position(0, seeking: false), at: start + .seconds(2))
        #expect(latch.pendingSeek == nil && !latch.mpvSeekActive)
    }
}
