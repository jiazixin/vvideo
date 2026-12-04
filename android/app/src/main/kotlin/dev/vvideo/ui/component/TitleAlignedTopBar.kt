package dev.vvideo.ui.component

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.HorizontalAlignmentLine
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.constrainHeight

private val TitleCenter = HorizontalAlignmentLine(::minOf)

// The line propagates through the text column, its padding and any adjacent avatar.
private val titleLine = Modifier.layout { measurable, constraints ->
    val title = measurable.measure(constraints)
    layout(title.width, title.height, mapOf(TitleCenter to title.height / 2)) { title.placeRelative(0, 0) }
}

internal data class TitleBarPlacement(val centerY: Int, val titleTop: Int, val height: Int)

internal fun titleBarPlacement(actionHeight: Int, titleCenter: Int, titleHeight: Int): TitleBarPlacement {
    val center = maxOf(actionHeight / 2, titleCenter)
    val titleTop = center - titleCenter
    val actionBottom = center - actionHeight / 2 + actionHeight
    return TitleBarPlacement(center, titleTop, maxOf(actionBottom, titleTop + titleHeight))
}

/** Apply the modifier supplied to [title] directly to the single-line title Text. */
@Composable
internal fun TitleAlignedTopBar(
    navigation: @Composable () -> Unit,
    title: @Composable (Modifier) -> Unit,
    actions: @Composable () -> Unit,
    modifier: Modifier = Modifier,
) {
    Layout(
        modifier = modifier.fillMaxWidth(),
        content = {
            Box { navigation() }
            Box { title(titleLine) }
            Box { actions() }
        },
    ) { (navSlot, titleSlot, actionSlot), constraints ->
        val loose = constraints.copy(minWidth = 0, minHeight = 0)
        val nav = navSlot.measure(loose)
        val action = actionSlot.measure(loose)
        val available = (constraints.maxWidth - nav.width - action.width).coerceAtLeast(0)
        val titleBlock = titleSlot.measure(loose.copy(maxWidth = available))
        val actionHeight = maxOf(nav.height, action.height)
        val titleCenter = titleBlock[TitleCenter]
        check(titleCenter in 0..titleBlock.height) { "The title must expose its measured center line" }
        val placement = titleBarPlacement(actionHeight, titleCenter, titleBlock.height)
        layout(constraints.maxWidth, constraints.constrainHeight(placement.height)) {
            nav.placeRelative(0, placement.centerY - nav.height / 2)
            titleBlock.placeRelative(nav.width, placement.titleTop)
            action.placeRelative(constraints.maxWidth - action.width, placement.centerY - action.height / 2)
        }
    }
}
