package dev.vvideo.ui.component

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TitleAlignedTopBarTest {
    @Test
    fun titleAndButtonsShareACenterAtDifferentTextSizes() {
        // Include a title taller than its touch targets and both odd and even line heights.
        for (lineHeight in listOf(22, 29, 33, 57)) {
            val titleOnly = titleBarPlacement(48, lineHeight / 2, lineHeight)
            for (subtitleHeight in listOf(0, 18, 27)) {
                val blockHeight = lineHeight + subtitleHeight
                val placement = titleBarPlacement(48, lineHeight / 2, blockHeight)
                assertEquals(placement.titleTop + lineHeight / 2, placement.centerY)
                assertEquals(titleOnly.titleTop, placement.titleTop)
                assertTrue(placement.centerY >= 24 && placement.titleTop >= 0)
                assertTrue(placement.height >= placement.centerY + 24)
                assertTrue(placement.height >= placement.titleTop + blockHeight)
            }
        }
    }

    @Test
    fun folderTitleCenterIncludesTheOffsetInsideItsClickableAvatarRow() {
        // A 22px title and 18px path are centered inside a 48px clickable row.
        val placement = titleBarPlacement(actionHeight = 48, titleCenter = 4 + 11, titleHeight = 48)
        assertEquals(TitleBarPlacement(centerY = 24, titleTop = 9, height = 57), placement)
    }
}
