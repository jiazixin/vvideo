#if os(iOS)
    import AVFoundation
    import Foundation
    import Testing

    @testable import MediaEngine

    @Suite(.serialized) @MainActor struct PlaybackSessionTests {
        @Test func nativeSeekReportsTargetBeforeReturningToTheRunLoop() async throws {
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".caf")
            defer { try? FileManager.default.removeItem(at: url) }
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
            let audio = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
            buffer.frameLength = buffer.frameCapacity
            let channels = try #require(buffer.floatChannelData)
            channels[0].update(repeating: 0, count: Int(buffer.frameLength))
            try audio.write(from: buffer)
            audio.close()

            let session = PlaybackSession()
            session.seek(to: 1)
            #expect(session.seconds == 0)
            // The media name selects AVPlayer. A local PCM track supplies a seekable two-second asset.
            await session.open(url: url, name: "native.mp4")
            session.setPaused(true)
            session.seek(to: 1.5)
            #expect(session.seconds == 1.5)
            session.update()
            #expect(session.seconds == 1.5)
            session.stop()
            #expect(session.seconds == 0)
            await session.releaseAudio()
        }

        @Test func muteFollowsTheActiveBackend() async {
            let session = PlaybackSession()
            // Only the audio properties are under test. Loading and decoding are covered by the UI fixtures.
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
            #expect(!session.isMuted)
            session.setMuted(true)
            for name in ["native.mp4", "fallback.mkv"] {
                await session.open(url: url, name: name)
                #expect(session.isMuted, "Opening \(name) should retain mute")
                session.setMuted(false)
                #expect(!session.isMuted)
                session.setMuted(true)
                #expect(session.isMuted, "Muting \(name) should take effect")
            }
            session.stop()
            #expect(session.isMuted)
            await session.releaseAudio()
        }
    }
#endif
