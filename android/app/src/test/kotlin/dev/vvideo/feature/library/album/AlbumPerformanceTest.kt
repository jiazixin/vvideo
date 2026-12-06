package dev.vvideo.feature.library.album

import dev.vvideo.data.library.PageWindow
import dev.vvideo.model.CaptureSource
import dev.vvideo.model.Directory
import dev.vvideo.model.Media
import dev.vvideo.model.MediaKind
import dev.vvideo.model.MediaPage
import dev.vvideo.model.MediaStatus
import dev.vvideo.ui.component.TimeLabels
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId
import java.util.Locale

class AlbumPerformanceTest {
    @Test
    fun cachedAlbumGeometryMatchesDirectCalculationAndReusesInstance() {
        val ratios = listOf(1.5f, 0.75f, 1.33f, 0.67f, 1.78f, 1.0f, 0.56f, 1.25f, 0.8f, 1.6f)
        val direct = AlbumGeometryCalculator.geometry(
            TelegramGroupedLayout.calculate(ratios, 3.5f, 1440f),
            1440f,
            3200f,
            1384f,
            7f,
        )
        val first = AlbumGeometryCalculator.cached(ratios, 3.5f, 1440f, 3200f, 1384f, 7f)
        val second = AlbumGeometryCalculator.cached(ratios, 3.5f, 1440f, 3200f, 1384f, 7f)
        assertEquals(direct, first)
        assertSame(first, second)
    }

    @Test
    fun pageWindowCachesFlattenedItemsUntilMutated() {
        val dir = Directory(id = 1, libraryId = "lib", parentId = 0, name = "media", revision = 1)
        fun page(prefix: String): MediaPage = MediaPage(
            directory = dir,
            items = List(10) { i ->
                Media(
                    id = "$prefix-$i",
                    version = "v1",
                    libraryId = "lib",
                    directoryId = 1,
                    name = "$prefix-$i.jpg",
                    kind = MediaKind.Image,
                    width = 100,
                    height = 100,
                    rotation = 0,
                    durationMs = 0,
                    size = 10,
                    effectiveTime = i.toLong(),
                    mtime = i.toLong(),
                    status = MediaStatus.Ready,
                    capturedRaw = "",
                    capturedSource = CaptureSource.Unknown,
                )
            },
            next = "next-$prefix",
            previous = "prev-$prefix",
            anchor = "",
            anchorFound = false,
            healthy = true,
        )
        val window = PageWindow()
        window.reset(page("a"), fromStart = true)
        val firstRead = window.items
        assertSame(firstRead, window.items)
        window.append(page("b"))
        val afterAppend = window.items
        assertEquals(20, afterAppend.size)
        assertSame(afterAppend, window.items)
        window.clear()
        assertTrue(window.items.isEmpty())
    }

    @Test
    fun cachedTimeLabelsFormatMatchesAcrossRepeatedCalls() {
        val labels = TimeLabels(
            today = "今天",
            yesterday = "昨天",
            datePattern = "M月d日 EEE",
            yearPattern = "yyyy年M月d日 EEE",
            recentPattern = "M月d日",
            oldPattern = "yyyy/M/d",
            weekdayPattern = "EEE",
            locale = Locale.CHINA,
        )
        val zone = ZoneId.of("Asia/Shanghai")
        val now = Instant.parse("2026-10-10T08:00:00Z")
        val sampleNanos = Instant.parse("2024-04-06T04:00:00Z").epochSecond * 1_000_000_000L
        val expected = labels.date(sampleNanos, now, zone)
        repeat(2000) {
            assertEquals(expected, labels.date(sampleNanos, now, zone))
        }
    }
}
