package dev.vvideo.feature.player

import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.unit.coerceAtLeast
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.dp
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import dev.vvideo.R
import dev.vvideo.ui.component.ActionIcon
import dev.vvideo.ui.component.mediaDuration
import dev.vvideo.ui.theme.ViewerColors
import dev.vvideo.ui.theme.fade
import kotlinx.coroutines.delay

/** How often the bar reads the player's position while it plays. */
private const val PROGRESS_POLL_MS = 250L

internal val PlaybackSpeeds = listOf(.5f, .75f, 1f, 1.25f, 1.5f, 2f)

internal fun speedLabel(speed: Float): String = if (speed % 1f == 0f) speed.toInt().toString() else speed.toString()

/** A drag along the bar: while [active], the thumb follows [target] (0..1) instead of the player. */
private class SeekDrag {
    var active by mutableStateOf(false)
    var target by mutableFloatStateOf(0f)
}

/**
 * [mediaId] names the page in front. Until the player has switched to it ([live]),
 * the bar shows that page's own start instead of the previous video's progress.
 */
@Composable
internal fun SeekBar(
    player: Player,
    mediaId: String,
    live: Boolean,
    expectedDurationMs: Long,
    enabled: Boolean,
    visible: Boolean,
    landscape: Boolean,
    onLandscape: () -> Unit,
    modifier: Modifier = Modifier,
    frozen: Boolean = false,
    speedMenu: Boolean,
    onSpeedMenu: (Boolean) -> Unit,
    onDragging: (Boolean) -> Unit,
) {
    var position by remember(mediaId) { mutableLongStateOf(0) }
    var duration by remember(mediaId) { mutableLongStateOf(0) }
    var buffered by remember(mediaId) { mutableLongStateOf(0) }
    var speed by remember(player) { mutableFloatStateOf(player.playbackParameters.speed) }
    val drag = remember(mediaId) { SeekDrag() }
    BackHandler(speedMenu) { onSpeedMenu(false) }
    DisposableEffect(player, frozen) {
        if (frozen) return@DisposableEffect onDispose {}
        speed = player.playbackParameters.speed
        val listener = object : Player.Listener {
            override fun onPlaybackParametersChanged(value: PlaybackParameters) {
                speed = value.speed
            }
        }
        player.addListener(listener)
        onDispose { player.removeListener(listener) }
    }
    // Progress reads stay in this subtree, never the page or pager.
    LaunchedEffect(player, mediaId, live) {
        if (!live) return@LaunchedEffect
        while (true) {
            duration = player.duration.coerceAtLeast(0)
            position = player.currentPosition.coerceAtLeast(0)
            buffered = player.bufferedPosition.coerceAtLeast(0)
            delay(PROGRESS_POLL_MS)
        }
    }
    // A seek moves the bar at once. Between polls the released thumb would otherwise
    // fall back to the position before the seek, then jump to the target.
    DisposableEffect(player, mediaId, live) {
        if (!live) return@DisposableEffect onDispose {}
        val listener = object : Player.Listener {
            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo,
                newPosition: Player.PositionInfo,
                reason: Int,
            ) {
                if (reason == Player.DISCONTINUITY_REASON_SEEK ||
                    reason == Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT
                ) {
                    position = newPosition.positionMs.coerceAtLeast(0)
                }
            }
        }
        player.addListener(listener)
        onDispose { player.removeListener(listener) }
    }
    DisposableEffect(mediaId) { onDispose { onDragging(false) } }
    val shownDuration = if (duration > 0) duration else expectedDurationMs.coerceAtLeast(0)
    val fraction = when {
        drag.active -> drag.target
        duration > 0 -> (position.toFloat() / duration).coerceIn(0f, 1f)
        else -> 0f
    }
    val enter = fadeIn(fade())
    val exit = fadeOut(fade())
    AnimatedVisibility(!visible, enter = enter, exit = exit) { ThinProgress(fraction) }
    AnimatedVisibility(visible, enter = enter, exit = exit) {
        Column(
            modifier.focusGroup()
                .background(BottomViewerGradient)
                .navigationBarsPadding()
                .padding(top = 40.dp)
                .padding(horizontal = 12.dp),
        ) {
            AnimatedVisibility(speedMenu, enter = enter, exit = exit) {
                SpeedMenu(speed) {
                    player.setPlaybackSpeed(it)
                    onSpeedMenu(false)
                }
            }
            // In a short landscape viewport the expanded strip and track share
            // the lower area with the clock, clear of the centered transport.
            val inlineTrack = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
            val track: @Composable () -> Unit = {
                SeekTrack(
                    player = player,
                    enabled = enabled,
                    durationMs = duration,
                    fraction = fraction,
                    bufferedFraction = if (duration > 0) {
                        (buffered.toFloat() / duration).coerceIn(
                            0f,
                            1f,
                        )
                    } else {
                        0f
                    },
                    drag = drag,
                    onDragging = onDragging,
                    onSeekInteract = { onSpeedMenu(false) },
                )
            }
            if (!inlineTrack) track()
            Row(
                Modifier.fillMaxWidth().heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    mediaDuration(if (drag.active) (drag.target * duration).toLong() else position),
                    color = Color.White,
                    style = MaterialTheme.typography.labelLarge,
                )
                Text(
                    " / " + mediaDuration(shownDuration),
                    color = Color.White.copy(alpha = .6f),
                    style = MaterialTheme.typography.labelLarge,
                )
                if (inlineTrack) {
                    Box(Modifier.weight(1f)) { track() }
                } else {
                    Spacer(Modifier.weight(1f))
                }
                SpeedButton(speed, speedMenu, enabled) { onSpeedMenu(!speedMenu) }
                if (landscape) {
                    ActionIcon(
                        R.drawable.ic_fullscreen,
                        R.string.fullscreen,
                        {
                            onSpeedMenu(false)
                            onLandscape()
                        },
                        tint = Color.White,
                    )
                }
            }
        }
    }
}

/** The bar alone, under hidden controls. */
@Composable
private fun ThinProgress(fraction: Float) {
    Canvas(Modifier.navigationBarsPadding().fillMaxWidth().height(2.dp)) {
        drawRect(Color.White.copy(alpha = .2f))
        drawRect(
            Color.White.copy(alpha = .85f),
            size = size.copy(width = size.width * fraction),
        )
    }
}

/**
 * The draggable bar with buffered and played lengths. A drag shows the target time
 * above the thumb and seeks when released; a tap seeks at once.
 */
@Composable
private fun SeekTrack(
    player: Player,
    enabled: Boolean,
    durationMs: Long,
    fraction: Float,
    bufferedFraction: Float,
    drag: SeekDrag,
    onDragging: (Boolean) -> Unit,
    onSeekInteract: () -> Unit,
) {
    val seekDescription = stringResource(R.string.seek)
    BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 4.dp)) {
        if (drag.active) {
            Text(
                mediaDuration((drag.target * durationMs).toLong()),
                Modifier.offset(
                    x = (maxWidth * drag.target - 24.dp).coerceIn(
                        0.dp,
                        (maxWidth - 48.dp).coerceAtLeast(0.dp),
                    ),
                    y = (-28).dp,
                ).background(Color.Black.copy(alpha = .65f), RoundedCornerShape(10.dp))
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                color = Color.White,
                style = MaterialTheme.typography.labelMedium,
            )
        }
        Canvas(
            Modifier.fillMaxWidth().height(48.dp).semantics {
                contentDescription = seekDescription
                progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f)
                setProgress { value ->
                    if (enabled && durationMs > 0) {
                        onSeekInteract()
                        player.seekTo((value.coerceIn(0f, 1f) * durationMs).toLong())
                        true
                    } else {
                        false
                    }
                }
            }.pointerInput(enabled, durationMs) {
                if (enabled && durationMs > 0) {
                    detectDragGestures(onDragStart = { point ->
                        onSeekInteract()
                        drag.active = true
                        drag.target = (point.x / size.width).coerceIn(0f, 1f)
                        onDragging(true)
                    }, onDragEnd = {
                        player.seekTo((drag.target * durationMs).toLong())
                        drag.active = false
                        onDragging(false)
                    }, onDragCancel = {
                        drag.active = false
                        onDragging(false)
                    }) { change, _ ->
                        change.consume()
                        drag.target = (change.position.x / size.width).coerceIn(0f, 1f)
                    }
                }
            }.pointerInput(enabled, durationMs) {
                if (enabled && durationMs > 0) {
                    detectTapGestures { point ->
                        onSeekInteract()
                        player.seekTo(((point.x / size.width).coerceIn(0f, 1f) * durationMs).toLong())
                    }
                }
            },
        ) {
            val y = size.height / 2
            val stroke = (if (drag.active) 5.dp else 3.dp).toPx()
            drawLine(
                Color.White.copy(alpha = .22f),
                Offset(0f, y),
                Offset(size.width, y),
                stroke,
                cap = StrokeCap.Round,
            )
            drawLine(
                Color.White.copy(alpha = .45f),
                Offset(0f, y),
                Offset(size.width * bufferedFraction, y),
                stroke,
                cap = StrokeCap.Round,
            )
            drawLine(
                Color.White,
                Offset(0f, y),
                Offset(size.width * fraction, y),
                stroke,
                cap = StrokeCap.Round,
            )
            drawCircle(
                Color.White,
                (if (drag.active) 9.dp else 7.dp).toPx(),
                Offset(size.width * fraction, y),
            )
        }
    }
}

@Composable
private fun SpeedButton(speed: Float, expanded: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val description = stringResource(R.string.speed)
    val active = speed != 1f || expanded
    val color = if (active) ViewerColors.Accent else Color.White
    Box(
        Modifier.heightIn(min = 48.dp).widthIn(min = 48.dp).clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.heightIn(min = 30.dp)
                .background(color.copy(alpha = if (active) .22f else .12f), CircleShape)
                .border(1.dp, color.copy(alpha = if (active) .60f else .20f), CircleShape)
                .padding(horizontal = 12.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                stringResource(R.string.speed_value, speedLabel(speed)),
                color = color,
                style = MaterialTheme.typography.labelLarge,
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun SpeedMenu(current: Float, onSelect: (Float) -> Unit) {
    val shape = RoundedCornerShape(14.dp)
    BoxWithConstraints(
        Modifier.fillMaxWidth().clip(shape)
            .background(ViewerColors.Sheet.copy(alpha = .94f))
            .border(1.dp, Color.White.copy(alpha = .12f), shape).padding(4.dp),
    ) {
        // Equal cells grow to fit the widest label at the user's font scale.
        // Only a strip wider than the viewport needs horizontal scrolling.
        Row(Modifier.horizontalScroll(rememberScrollState()).widthIn(min = maxWidth).width(IntrinsicSize.Max)) {
            for (option in PlaybackSpeeds) {
                val label = stringResource(R.string.speed_value, speedLabel(option))
                val selected = option == current
                val optionShape = RoundedCornerShape(10.dp)
                val highlight = if (selected) {
                    Modifier.background(Color(0xFF1D3550), optionShape)
                        .border(1.dp, ViewerColors.Accent.copy(alpha = .35f), optionShape)
                } else {
                    Modifier
                }
                Box(
                    Modifier.weight(1f).widthIn(min = 48.dp).heightIn(min = 48.dp)
                        .clip(optionShape).then(highlight)
                        .selectable(selected, role = Role.RadioButton) { onSelect(option) }
                        .semantics { contentDescription = label }
                        .padding(horizontal = 2.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        label,
                        color = if (selected) ViewerColors.Accent else Color.White,
                        style = MaterialTheme.typography.labelMedium,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }
        }
    }
}
