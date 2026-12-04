package dev.vvideo.feature.library

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import dev.vvideo.R
import dev.vvideo.data.library.LibraryError
import dev.vvideo.data.library.ServiceCategory
import dev.vvideo.ui.component.ActionIcon
import dev.vvideo.ui.component.EmptyState
import dev.vvideo.ui.theme.LocalVVColors
import dev.vvideo.ui.theme.Motion
import dev.vvideo.ui.theme.fade
import dev.vvideo.ui.theme.move
import kotlinx.coroutines.delay

/** A refresh behind a shown list waits this long before it shows a spinner. */
private const val SPINNER_DELAY_MS = 300L

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun HomeScreen(
    state: LibraryUiState,
    directoryCover: DirectoryCoverContent,
    onSettings: () -> Unit,
    onOpen: (Long) -> Unit,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
    onConnection: () -> Unit = onSettings,
) {
    val colors = LocalVVColors.current
    val quick = fade<Float>()
    val slow = fade<Float>(Motion.CHANGE)
    val resize = move<IntSize>()
    val status = when {
        state.busy && state.libraries.isEmpty() -> R.string.status_connecting
        state.error && state.failure is LibraryError.Unauthenticated -> R.string.status_bad_token
        state.error -> when (val failure = state.failure) {
            LibraryError.Unreachable -> R.string.status_waiting_network
            LibraryError.Timeout -> R.string.status_timeout
            is LibraryError.InvalidResponse -> R.string.status_invalid_response
            is LibraryError.Service -> when (failure.category) {
                ServiceCategory.Forbidden -> R.string.status_forbidden
                ServiceCategory.Missing -> R.string.status_missing
                ServiceCategory.Conflict -> R.string.status_conflict
                ServiceCategory.Busy -> R.string.status_busy
                else -> R.string.status_service_error
            }
            else -> R.string.status_service_error
        }
        else -> R.string.home_title
    }
    // A refresh behind a shown list only gets a spinner once it is slow enough
    // to notice, so a quick reload does not shift the title back and forth.
    var spinner by remember { mutableStateOf(state.busy) }
    LaunchedEffect(state.busy) {
        if (state.busy) {
            if (state.libraries.isNotEmpty()) delay(SPINNER_DELAY_MS)
            spinner = true
        } else {
            spinner = false
        }
    }
    // The title only acts while it reports a problem: retry, or fix the credential.
    val action = when {
        !state.error || state.busy -> null
        state.failure is LibraryError.Unauthenticated -> onConnection
        else -> onRetry
    }
    Scaffold(modifier = modifier, containerColor = colors.bgPage, topBar = {
        TopAppBar(
            expandedHeight = 56.dp,
            title = {
                Row(
                    if (action != null) Modifier.heightIn(min = 48.dp).clickable(onClick = action) else Modifier,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    AnimatedVisibility(
                        spinner,
                        enter = fadeIn(fade()) + expandHorizontally(move()),
                        exit = fadeOut(fade()) + shrinkHorizontally(move()),
                    ) {
                        CircularProgressIndicator(
                            Modifier.padding(end = 8.dp).size(16.dp),
                            strokeWidth = 2.dp,
                        )
                    }
                    val color by animateColorAsState(
                        if (state.failure is LibraryError.Unauthenticated) colors.warn else colors.textPrimary,
                        fade(),
                        label = "home-title-color",
                    )
                    AnimatedContent(
                        status,
                        transitionSpec = {
                            fadeIn(quick) togetherWith fadeOut(quick) using
                                SizeTransform(clip = false) { _, _ -> resize }
                        },
                        label = "home-title",
                    ) { Text(stringResource(it), color = color) }
                }
            },
            actions = { ActionIcon(R.drawable.ic_settings, R.string.settings, onSettings) },
            colors = TopAppBarDefaults.topAppBarColors(containerColor = colors.bgSurface),
        )
    }) { padding ->
        // The library list fades in once on arrival; its rows have no entrance animation of their own.
        AnimatedContent(
            state.libraries.isEmpty(),
            Modifier.padding(padding),
            transitionSpec = { fadeIn(slow) togetherWith fadeOut(slow) },
            label = "home-content",
        ) { empty ->
            if (empty) {
                if (!state.busy && !state.error) {
                    EmptyState(stringResource(R.string.empty_roots))
                } else {
                    Box(
                        Modifier.fillMaxSize(),
                    )
                }
            } else {
                LazyColumn(Modifier.fillMaxSize()) {
                    items(state.libraries.chunked(2), key = { it.first().id }) { row ->
                        DirectoryCardRow(row, alignStatus = true) { lib ->
                            DirectoryCard(lib.name, onClick = { onOpen(lib.directoryId) }, healthy = lib.healthy) {
                                directoryCover(lib.directoryId, lib.coverVersion)
                            }
                        }
                    }
                }
            }
        }
    }
}

@androidx.compose.ui.tooling.preview.Preview(showBackground = true, fontScale = 1.5f)
@Composable
private fun HomeScreenPreview() {
    dev.vvideo.ui.theme.AppTheme {
        HomeScreen(
            state = LibraryUiState(libraries = listOf(dev.vvideo.model.Library("preview", "家庭相册", 1, true))),
            directoryCover = { id, _ -> FolderArt(id) },
            onSettings = {},
            onOpen = {},
            onRetry = {},
        )
    }
}
