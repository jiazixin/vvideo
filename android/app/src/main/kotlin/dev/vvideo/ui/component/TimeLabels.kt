package dev.vvideo.ui.component

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

private const val MAX_TIMESTAMP_FORMATTERS = 32

/** Formatting inputs come from resources; clock and zone are injectable for boundary tests. */
internal data class TimeLabels(
    val today: String,
    val yesterday: String,
    val datePattern: String,
    val yearPattern: String,
    val recentPattern: String,
    val oldPattern: String,
    val weekdayPattern: String,
    val locale: Locale = Locale.getDefault(),
) {
    private val timeFormatter by lazy(LazyThreadSafetyMode.PUBLICATION) {
        DateTimeFormatter.ofPattern("HH:mm", locale)
    }
    private val weekdayFormatter by lazy(LazyThreadSafetyMode.PUBLICATION) {
        DateTimeFormatter.ofPattern(weekdayPattern, locale)
    }
    private val recentFormatter by lazy(LazyThreadSafetyMode.PUBLICATION) {
        DateTimeFormatter.ofPattern(recentPattern, locale)
    }
    private val oldFormatter by lazy(LazyThreadSafetyMode.PUBLICATION) {
        DateTimeFormatter.ofPattern(oldPattern, locale)
    }
    private val dateFormatter by lazy(LazyThreadSafetyMode.PUBLICATION) {
        DateTimeFormatter.ofPattern(datePattern, locale)
    }
    private val yearFormatter by lazy(LazyThreadSafetyMode.PUBLICATION) {
        DateTimeFormatter.ofPattern(yearPattern, locale)
    }

    fun recent(millis: Long, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val value = Instant.ofEpochMilli(millis).atZone(zone)
        val date = value.toLocalDate()
        val current = now.atZone(zone).toLocalDate()
        val days = ChronoUnit.DAYS.between(date, current)
        return when {
            days == 0L -> value.format(timeFormatter)
            days == 1L -> yesterday
            days in 2..6 -> value.format(weekdayFormatter)
            date.year == current.year -> value.format(recentFormatter)
            else -> value.format(oldFormatter)
        }
    }

    fun date(nanos: Long, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val value = instant(nanos).atZone(zone)
        val current = now.atZone(zone).toLocalDate()
        return when (value.toLocalDate()) {
            current -> today
            current.minusDays(1) -> yesterday
            else -> value.format(if (value.year == current.year) dateFormatter else yearFormatter)
        }
    }

    companion object {
        private val timestampFormatters = ConcurrentHashMap<Pair<String, Locale>, DateTimeFormatter>()

        fun instant(nanos: Long): Instant = Instant.ofEpochSecond(
            Math.floorDiv(nanos, 1_000_000_000L),
            Math.floorMod(nanos, 1_000_000_000L),
        )

        fun timestamp(
            nanos: Long,
            pattern: String,
            zone: ZoneId = ZoneId.systemDefault(),
            locale: Locale = Locale.getDefault(),
        ): String {
            val key = pattern to locale
            val formatter = timestampFormatters[key] ?: DateTimeFormatter.ofPattern(pattern, locale).also {
                if (timestampFormatters.size >= MAX_TIMESTAMP_FORMATTERS) {
                    timestampFormatters.clear()
                }
                timestampFormatters[key] = it
            }
            return instant(nanos).atZone(zone).format(formatter)
        }
    }
}
