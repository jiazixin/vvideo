/*
 * Album layout ported from Telegram for Android: MessageObject.GroupedMessages.calculate()
 * and GroupedMessagePosition (https://github.com/DrKLO/Telegram, master 0aae959806c5).
 * Telegram for Android is licensed under GNU GPL v. 2 or later;
 * Copyright Nikolai Kudashov, 2013-2018.
 *
 * Translated to Kotlin for vvideo, which is licensed under GNU GPL v. 3 or later.
 * Only the photo/video album case of an incoming channel post is kept: document and
 * music groups, captions, outgoing bubbles, avatars and the share button are not
 * part of a vvideo album. The arithmetic, constants and rounding are unchanged.
 */
package dev.vvideo.feature.library.album

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

internal const val POSITION_FLAG_LEFT = 1
internal const val POSITION_FLAG_RIGHT = 2
internal const val POSITION_FLAG_TOP = 4
internal const val POSITION_FLAG_BOTTOM = 8

/**
 * One item's cell. Columns and rows are [minX]..[maxX] and [minY]..[maxY]. [pw] is the
 * width in units of [TelegramGroupedLayout.MAX_SIZE_WIDTH]; [ph] the height as a
 * fraction of [TelegramGroupedLayout.MAX_SIZE_HEIGHT]. A cell spanning several rows
 * carries the heights of the rows beside it in [siblingHeights]; a cell to the right
 * of such a cell starts [leftSpanOffset] width units from the left.
 */
internal class GroupedPosition(val aspectRatio: Float) {
    var minX = 0
    var maxX = 0
    var minY = 0
    var maxY = 0
    var pw = 0
    var ph = 0f
    var flags = 0
    var spanSize = 0
    var leftSpanOffset = 0
    var siblingHeights: FloatArray? = null

    fun set(minX: Int, maxX: Int, minY: Int, maxY: Int, w: Int, h: Float, flags: Int) {
        this.minX = minX
        this.maxX = maxX
        this.minY = minY
        this.maxY = maxY
        this.pw = w
        this.spanSize = w
        this.ph = h
        this.flags = flags
    }
}

internal object TelegramGroupedLayout {
    const val MAX_SIZE_WIDTH = 800
    const val MAX_SIZE_HEIGHT = 814.0f

    /**
     * Positions for items with the given width/height [ratios] (at most ten).
     * [density] and [minDisplaySide] (in px) stand in for Telegram's AndroidUtilities:
     * several of its limits are dp values, so the result depends on the device.
     */
    fun calculate(ratios: List<Float>, density: Float, minDisplaySide: Float): List<GroupedPosition> {
        require(ratios.size <= 10)
        require(minDisplaySide > 0f && density > 0f)
        val count = ratios.size
        if (count == 0) return emptyList()
        fun dp(value: Float): Int = if (value == 0f) 0 else ceil(density * value).toInt()

        val maxSizeWidth = MAX_SIZE_WIDTH
        val maxSizeHeight = MAX_SIZE_HEIGHT
        val proportions = StringBuilder()
        var averageAspectRatio = 1.0f
        var forceCalc = false
        val posArray = ratios.map { ratio ->
            val position = GroupedPosition(if (ratio.isFinite() && ratio > 0f) ratio else 1.0f)
            when {
                position.aspectRatio > 1.2f -> proportions.append("w")
                position.aspectRatio < 0.8f -> proportions.append("n")
                else -> proportions.append("q")
            }
            averageAspectRatio += position.aspectRatio
            if (position.aspectRatio > 2.0f) forceCalc = true
            position
        }

        val minHeight = dp(120f)
        val minWidth = (dp(120f) / (minDisplaySide / maxSizeWidth.toFloat())).toInt()
        val paddingsWidth = (dp(40f) / (minDisplaySide / maxSizeWidth.toFloat())).toInt()
        val maxAspectRatio = maxSizeWidth / maxSizeHeight
        averageAspectRatio /= count
        val minH = dp(100f) / maxSizeHeight

        if (count == 1) {
            // Telegram draws a single item as a plain message; this is the grouped
            // branch it keeps for one item.
            val position1 = posArray[0]
            val height = Math.round(
                min(
                    maxSizeWidth / position1.aspectRatio,
                    min(maxSizeWidth / position1.aspectRatio, maxSizeHeight / 2.0f),
                ),
            ) / maxSizeHeight
            position1.set(
                0,
                0,
                0,
                0,
                maxSizeWidth,
                height,
                POSITION_FLAG_LEFT or POSITION_FLAG_RIGHT or POSITION_FLAG_TOP or POSITION_FLAG_BOTTOM,
            )
        } else if (!forceCalc && (count == 2 || count == 3 || count == 4)) {
            if (count == 2) {
                val position1 = posArray[0]
                val position2 = posArray[1]
                val pString = proportions.toString()
                if (pString == "ww" &&
                    averageAspectRatio > 1.4 * maxAspectRatio &&
                    position1.aspectRatio - position2.aspectRatio < 0.2
                ) {
                    val height = Math.round(
                        min(
                            maxSizeWidth / position1.aspectRatio,
                            min(maxSizeWidth / position2.aspectRatio, maxSizeHeight / 2.0f),
                        ),
                    ) / maxSizeHeight
                    position1.set(
                        0,
                        0,
                        0,
                        0,
                        maxSizeWidth,
                        height,
                        POSITION_FLAG_LEFT or POSITION_FLAG_RIGHT or POSITION_FLAG_TOP,
                    )
                    position2.set(
                        0,
                        0,
                        1,
                        1,
                        maxSizeWidth,
                        height,
                        POSITION_FLAG_LEFT or POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM,
                    )
                } else if (pString == "ww" || pString == "qq") {
                    val width = maxSizeWidth / 2
                    val height = Math.round(
                        min(
                            width / position1.aspectRatio,
                            min(width / position2.aspectRatio, maxSizeHeight),
                        ),
                    ) / maxSizeHeight
                    position1.set(
                        0,
                        0,
                        0,
                        0,
                        width,
                        height,
                        POSITION_FLAG_LEFT or POSITION_FLAG_BOTTOM or POSITION_FLAG_TOP,
                    )
                    position2.set(
                        1,
                        1,
                        0,
                        0,
                        width,
                        height,
                        POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM or POSITION_FLAG_TOP,
                    )
                } else {
                    var secondWidth = max(
                        0.4f * maxSizeWidth,
                        Math.round(
                            maxSizeWidth / position1.aspectRatio /
                                (1.0f / position1.aspectRatio + 1.0f / position2.aspectRatio),
                        )
                            .toFloat(),
                    ).toInt()
                    var firstWidth = maxSizeWidth - secondWidth
                    if (firstWidth < minWidth) {
                        val diff = minWidth - firstWidth
                        firstWidth = minWidth
                        secondWidth -= diff
                    }
                    val height = min(
                        maxSizeHeight,
                        Math.round(
                            min(
                                firstWidth / position1.aspectRatio,
                                secondWidth / position2.aspectRatio,
                            ),
                        ).toFloat(),
                    ) / maxSizeHeight
                    position1.set(
                        0,
                        0,
                        0,
                        0,
                        firstWidth,
                        height,
                        POSITION_FLAG_LEFT or POSITION_FLAG_BOTTOM or POSITION_FLAG_TOP,
                    )
                    position2.set(
                        1,
                        1,
                        0,
                        0,
                        secondWidth,
                        height,
                        POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM or POSITION_FLAG_TOP,
                    )
                }
            } else if (count == 3) {
                val position1 = posArray[0]
                val position2 = posArray[1]
                val position3 = posArray[2]
                if (proportions[0] == 'n') {
                    val thirdHeight = min(
                        maxSizeHeight * 0.5f,
                        Math.round(
                            position2.aspectRatio * maxSizeWidth / (position3.aspectRatio + position2.aspectRatio),
                        )
                            .toFloat(),
                    )
                    val secondHeight = maxSizeHeight - thirdHeight
                    val rightWidth = max(
                        minWidth.toFloat(),
                        min(
                            maxSizeWidth * 0.5f,
                            Math.round(
                                min(
                                    thirdHeight * position3.aspectRatio,
                                    secondHeight * position2.aspectRatio,
                                ),
                            ).toFloat(),
                        ),
                    ).toInt()
                    val leftWidth = Math.round(
                        min(
                            maxSizeHeight * position1.aspectRatio + paddingsWidth,
                            (maxSizeWidth - rightWidth).toFloat(),
                        ),
                    )
                    position1.set(
                        0,
                        0,
                        0,
                        1,
                        leftWidth,
                        1.0f,
                        POSITION_FLAG_LEFT or POSITION_FLAG_BOTTOM or POSITION_FLAG_TOP,
                    )
                    position2.set(
                        1,
                        1,
                        0,
                        0,
                        rightWidth,
                        secondHeight / maxSizeHeight,
                        POSITION_FLAG_RIGHT or POSITION_FLAG_TOP,
                    )
                    position3.set(
                        0,
                        1,
                        1,
                        1,
                        rightWidth,
                        thirdHeight / maxSizeHeight,
                        POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM,
                    )
                    position3.spanSize = maxSizeWidth
                    position1.siblingHeights =
                        floatArrayOf(thirdHeight / maxSizeHeight, secondHeight / maxSizeHeight)
                    position2.spanSize = maxSizeWidth - leftWidth
                    position3.leftSpanOffset = leftWidth
                } else {
                    val firstHeight = Math.round(
                        min(
                            maxSizeWidth / position1.aspectRatio,
                            maxSizeHeight * 0.66f,
                        ),
                    ) / maxSizeHeight
                    position1.set(
                        0,
                        1,
                        0,
                        0,
                        maxSizeWidth,
                        firstHeight,
                        POSITION_FLAG_LEFT or POSITION_FLAG_RIGHT or POSITION_FLAG_TOP,
                    )
                    val width = maxSizeWidth / 2
                    // Telegram subtracts the fraction firstHeight from maxSizeHeight here; kept as is.
                    var secondHeight = min(
                        maxSizeHeight - firstHeight,
                        Math.round(
                            min(
                                width / position2.aspectRatio,
                                width / position3.aspectRatio,
                            ),
                        ).toFloat(),
                    ) / maxSizeHeight
                    if (secondHeight < minH) secondHeight = minH
                    position2.set(
                        0,
                        0,
                        1,
                        1,
                        width,
                        secondHeight,
                        POSITION_FLAG_LEFT or POSITION_FLAG_BOTTOM,
                    )
                    position3.set(
                        1,
                        1,
                        1,
                        1,
                        width,
                        secondHeight,
                        POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM,
                    )
                }
            } else {
                val position1 = posArray[0]
                val position2 = posArray[1]
                val position3 = posArray[2]
                val position4 = posArray[3]
                if (proportions[0] == 'w') {
                    val h0 = Math.round(
                        min(
                            maxSizeWidth / position1.aspectRatio,
                            maxSizeHeight * 0.66f,
                        ),
                    ) / maxSizeHeight
                    position1.set(
                        0,
                        2,
                        0,
                        0,
                        maxSizeWidth,
                        h0,
                        POSITION_FLAG_LEFT or POSITION_FLAG_RIGHT or POSITION_FLAG_TOP,
                    )
                    var h =
                        Math.round(
                            maxSizeWidth / (position2.aspectRatio + position3.aspectRatio + position4.aspectRatio),
                        )
                            .toFloat()
                    var w0 = max(
                        minWidth.toFloat(),
                        min(maxSizeWidth * 0.4f, h * position2.aspectRatio),
                    ).toInt()
                    var w2 = max(
                        max(minWidth.toFloat(), maxSizeWidth * 0.33f),
                        h * position4.aspectRatio,
                    ).toInt()
                    var w1 = maxSizeWidth - w0 - w2
                    if (w1 < dp(58f)) {
                        val diff = dp(58f) - w1
                        w1 = dp(58f)
                        w0 -= diff / 2
                        w2 -= (diff - diff / 2)
                    }
                    h = min(maxSizeHeight - h0, h)
                    h /= maxSizeHeight
                    if (h < minH) h = minH
                    position2.set(0, 0, 1, 1, w0, h, POSITION_FLAG_LEFT or POSITION_FLAG_BOTTOM)
                    position3.set(1, 1, 1, 1, w1, h, POSITION_FLAG_BOTTOM)
                    position4.set(2, 2, 1, 1, w2, h, POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM)
                } else {
                    val w = max(
                        minWidth,
                        Math.round(
                            maxSizeHeight / (
                                1.0f / position2.aspectRatio + 1.0f / position3.aspectRatio +
                                    1.0f / position4.aspectRatio
                                ),
                        ),
                    )
                    val h0 = min(
                        0.33f,
                        max(minHeight.toFloat(), w / position2.aspectRatio) / maxSizeHeight,
                    )
                    val h1 = min(
                        0.33f,
                        max(minHeight.toFloat(), w / position3.aspectRatio) / maxSizeHeight,
                    )
                    val h2 = 1.0f - h0 - h1
                    val w0 = Math.round(
                        min(
                            maxSizeHeight * position1.aspectRatio + paddingsWidth,
                            (maxSizeWidth - w).toFloat(),
                        ),
                    )
                    position1.set(
                        0,
                        0,
                        0,
                        2,
                        w0,
                        h0 + h1 + h2,
                        POSITION_FLAG_LEFT or POSITION_FLAG_TOP or POSITION_FLAG_BOTTOM,
                    )
                    position2.set(1, 1, 0, 0, w, h0, POSITION_FLAG_RIGHT or POSITION_FLAG_TOP)
                    position3.set(0, 1, 1, 1, w, h1, POSITION_FLAG_RIGHT)
                    position3.spanSize = maxSizeWidth
                    position4.set(0, 1, 2, 2, w, h2, POSITION_FLAG_RIGHT or POSITION_FLAG_BOTTOM)
                    position4.spanSize = maxSizeWidth
                    position2.spanSize = maxSizeWidth - w0
                    position3.leftSpanOffset = w0
                    position4.leftSpanOffset = w0
                    position1.siblingHeights = floatArrayOf(h0, h1, h2)
                }
            }
        } else {
            val croppedRatios = FloatArray(count) { a ->
                val ratio = if (averageAspectRatio > 1.1f) {
                    max(1.0f, posArray[a].aspectRatio)
                } else {
                    min(1.0f, posArray[a].aspectRatio)
                }
                max(0.66667f, min(1.7f, ratio))
            }

            fun multiHeight(start: Int, end: Int): Float {
                var sum = 0f
                for (a in start until end) sum += croppedRatios[a]
                return maxSizeWidth / sum
            }

            var hasOptimal = false
            var optimalDiff = 0.0f
            var bestLineCount = 0
            var bestC0 = 0
            var bestC1 = 0
            var bestC2 = 0
            var bestC3 = 0
            var bestH0 = 0f
            var bestH1 = 0f
            var bestH2 = 0f
            var bestH3 = 0f
            val maxHeight = (maxSizeWidth / 3 * 4).toFloat()

            fun consider(
                lines: Int,
                c0: Int,
                c1: Int,
                c2: Int,
                c3: Int,
                h0: Float,
                h1: Float,
                h2: Float,
                h3: Float,
            ) {
                var height = h0 + h1
                var minLineHeight = min(h0, h1)
                if (lines > 2) {
                    height += h2
                    if (h2 < minLineHeight) minLineHeight = h2
                }
                if (lines > 3) {
                    height += h3
                    if (h3 < minLineHeight) minLineHeight = h3
                }
                var diff = abs(height - maxHeight)
                if (c0 > c1 || (lines > 2 && c1 > c2) || (lines > 3 && c2 > c3)) {
                    diff *= 1.2f
                }
                if (minLineHeight < minWidth) diff *= 1.5f
                if (!hasOptimal || diff < optimalDiff) {
                    hasOptimal = true
                    optimalDiff = diff
                    bestLineCount = lines
                    bestC0 = c0
                    bestC1 = c1
                    bestC2 = c2
                    bestC3 = c3
                    bestH0 = h0
                    bestH1 = h1
                    bestH2 = h2
                    bestH3 = h3
                }
            }

            for (firstLine in 1 until count) {
                val secondLine = count - firstLine
                if (firstLine > 3 || secondLine > 3) continue
                consider(
                    2,
                    firstLine,
                    secondLine,
                    0,
                    0,
                    multiHeight(0, firstLine),
                    multiHeight(firstLine, count),
                    0f,
                    0f,
                )
            }
            val secondLineLimit = if (averageAspectRatio < 0.85f) 4 else 3
            for (firstLine in 1 until count - 1) {
                if (firstLine > 3) continue
                val h0 = multiHeight(0, firstLine)
                for (secondLine in 1 until count - firstLine) {
                    val thirdLine = count - firstLine - secondLine
                    if (secondLine > secondLineLimit || thirdLine > 3) continue
                    consider(
                        3,
                        firstLine,
                        secondLine,
                        thirdLine,
                        0,
                        h0,
                        multiHeight(firstLine, firstLine + secondLine),
                        multiHeight(firstLine + secondLine, count),
                        0f,
                    )
                }
            }
            for (firstLine in 1 until count - 2) {
                if (firstLine > 3) continue
                val h0 = multiHeight(0, firstLine)
                for (secondLine in 1 until count - firstLine) {
                    if (secondLine > 3) continue
                    val h1 = multiHeight(firstLine, firstLine + secondLine)
                    for (thirdLine in 1 until count - firstLine - secondLine) {
                        val fourthLine = count - firstLine - secondLine - thirdLine
                        if (thirdLine > 3 || fourthLine > 3) continue
                        consider(
                            4,
                            firstLine,
                            secondLine,
                            thirdLine,
                            fourthLine,
                            h0,
                            h1,
                            multiHeight(
                                firstLine + secondLine,
                                firstLine + secondLine + thirdLine,
                            ),
                            multiHeight(firstLine + secondLine + thirdLine, count),
                        )
                    }
                }
            }
            if (!hasOptimal) return emptyList()

            var index = 0
            for (i in 0 until bestLineCount) {
                val c = when (i) {
                    0 -> bestC0
                    1 -> bestC1
                    2 -> bestC2
                    else -> bestC3
                }
                val lineHeight = when (i) {
                    0 -> bestH0
                    1 -> bestH1
                    2 -> bestH2
                    else -> bestH3
                }
                var spanLeft = maxSizeWidth
                for (k in 0 until c) {
                    val ratio = croppedRatios[index]
                    val width = (ratio * lineHeight).toInt()
                    spanLeft -= width
                    val pos = posArray[index]
                    var flags = 0
                    if (i == 0) flags = flags or POSITION_FLAG_TOP
                    if (i == bestLineCount - 1) flags = flags or POSITION_FLAG_BOTTOM
                    if (k == 0) flags = flags or POSITION_FLAG_LEFT
                    if (k == c - 1) flags = flags or POSITION_FLAG_RIGHT
                    pos.set(k, k, i, i, width, max(minH, lineHeight / maxSizeHeight), flags)
                    index++
                }
                // The last position of the line takes the width rounding left over.
                val last = posArray[index - 1]
                last.pw += spanLeft
                last.spanSize += spanLeft
            }
        }
        return posArray
    }
}
