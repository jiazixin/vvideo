package dev.vvideo.feature.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.vvideo.R
import dev.vvideo.model.Media
import dev.vvideo.ui.component.ActionIcon
import dev.vvideo.ui.component.TimeLabels
import dev.vvideo.ui.component.TitleAlignedTopBar
import dev.vvideo.ui.theme.LocalDispatchers
import kotlinx.coroutines.withContext

internal val TopViewerGradient =
    Brush.verticalGradient(listOf(Color.Black.copy(alpha = .62f), Color.Transparent))

internal val BottomViewerGradient =
    Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = .85f)))

/**
 * Back · name and time · details. Details is the only remaining action, so it
 * is a direct button rather than a one-item menu.
 */
@Composable
internal fun PlayerChrome(item: Media?, onBack: () -> Unit, onDetails: () -> Unit, modifier: Modifier = Modifier) {
    val pattern = stringResource(R.string.viewer_time_pattern)
    val dispatchers = LocalDispatchers.current
    // Keyed by the item so a new page never shows the previous page's time while its own is formatted.
    val time by produceState("", item?.id, item?.effectiveTime, pattern) {
        value = ""
        value = withContext(dispatchers.default) {
            item?.let {
                TimeLabels.timestamp(
                    it.effectiveTime,
                    pattern,
                )
            }.orEmpty()
        }
    }
    TitleAlignedTopBar(
        modifier = modifier.background(TopViewerGradient).statusBarsPadding()
            .padding(start = 4.dp, end = 4.dp, bottom = 32.dp).heightIn(min = 56.dp),
        navigation = {
            ActionIcon(R.drawable.ic_back, R.string.back, onBack, Modifier.size(48.dp), tint = Color.White)
        },
        title = { line ->
            Column(Modifier.padding(horizontal = 8.dp)) {
                Text(
                    item?.name.orEmpty(),
                    modifier = line,
                    color = Color.White,
                    style = MaterialTheme.typography.titleSmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    time,
                    color = Color.White.copy(alpha = .72f),
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 1,
                )
            }
        },
        actions = {
            if (item != null) {
                ActionIcon(
                    R.drawable.ic_info,
                    R.string.media_details,
                    onDetails,
                    Modifier.size(48.dp),
                    tint = Color.White,
                )
            }
        },
    )
}
