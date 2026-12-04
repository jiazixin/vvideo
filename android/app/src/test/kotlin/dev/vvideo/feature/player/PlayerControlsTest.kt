package dev.vvideo.feature.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayerControlsTest {
    @Test
    fun bothPlaybackStatesShowTransportOnlyOnAReadyVisiblePage() {
        for (playing in listOf(true, false)) {
            val ready = ViewerPresentation(transportReady = true, playing = playing)
            assertTrue(ready.showTransport)
            assertFalse(ready.copy(controlsVisible = false).showTransport)
            assertFalse(ready.copy(swiping = true).showTransport)
            assertFalse(ready.copy(transportReady = false).showTransport)
            assertFalse(ready.copy(buffering = true).showTransport)
        }
    }

    @Test
    fun speedStripShowsAllSixCompactLabelsInOrder() {
        assertEquals(listOf("0.5", "0.75", "1", "1.25", "1.5", "2"), PlaybackSpeeds.map(::speedLabel))
    }
}
