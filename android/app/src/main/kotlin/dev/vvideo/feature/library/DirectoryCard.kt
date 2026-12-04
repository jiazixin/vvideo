package dev.vvideo.feature.library

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.vvideo.R
import dev.vvideo.model.Directory
import dev.vvideo.ui.theme.LocalVVColors

@Composable
internal fun DirectoryCardRow(row: List<Directory>, cover: DirectoryCoverContent, onOpen: (Long) -> Unit) {
    DirectoryCardRow(row) { directory ->
        DirectoryCard(directory.name, onClick = { onOpen(directory.id) }) {
            cover(directory.id, directory.coverVersion)
        }
    }
}

@Composable
internal fun <T> DirectoryCardRow(row: List<T>, alignStatus: Boolean = false, card: @Composable (T) -> Unit) {
    // Status text can wrap with large fonts. Match the taller home card while
    // subfolder rows already have equal heights from their two-line titles.
    val rowHeight = if (alignStatus) Modifier.height(IntrinsicSize.Min) else Modifier
    val cardHeight = if (alignStatus) Modifier.fillMaxHeight() else Modifier
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 5.dp).then(rowHeight),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        row.forEach { item ->
            Box(Modifier.weight(1f).then(cardHeight), propagateMinConstraints = true) { card(item) }
        }
        if (row.size == 1) Spacer(Modifier.weight(1f))
    }
}

@Composable
internal fun DirectoryCard(name: String, onClick: () -> Unit, healthy: Boolean? = null, cover: @Composable () -> Unit) {
    val colors = LocalVVColors.current
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(14.dp),
        color = colors.bgSurface,
        border = BorderStroke(1.dp, colors.divider),
    ) {
        Column {
            Box(Modifier.fillMaxWidth().aspectRatio(1f)) { cover() }
            Column(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 10.dp, vertical = 8.dp)) {
                Text(
                    name,
                    color = if (healthy == false) colors.warn else colors.textPrimary,
                    style = MaterialTheme.typography.titleSmall,
                    minLines = 2,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (healthy != null) {
                    Row(
                        Modifier.padding(top = 3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(Modifier.size(7.dp).background(if (healthy) colors.online else colors.warn, CircleShape))
                        Text(
                            stringResource(if (healthy) R.string.library_online else R.string.library_offline),
                            color = if (healthy) colors.textSecondary else colors.warn,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        }
    }
}
