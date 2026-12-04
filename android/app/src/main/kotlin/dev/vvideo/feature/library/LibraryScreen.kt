package dev.vvideo.feature.library

import androidx.activity.ExperimentalActivityApi
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import dev.vvideo.data.library.PageEdge
import dev.vvideo.model.Media
import dev.vvideo.model.MediaKind
import dev.vvideo.model.Sort
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.sample

private const val VIEWPORT_SAMPLE_MS = 200L

/** The library list while no folder is open, otherwise the open folder. */
@OptIn(FlowPreview::class, ExperimentalActivityApi::class)
@Composable
internal fun LibraryScreen(
    state: LibraryUiState,
    thumbnail: ThumbnailContent,
    directoryCover: DirectoryCoverContent,
    onViewport: (String, Int, Int) -> Unit,
    onResize: () -> Unit,
    onInteraction: (Boolean) -> Unit,
    onPage: (PageEdge) -> Unit,
    onSubfolderPage: (PageEdge) -> Unit,
    onSettings: () -> Unit,
    onBack: () -> Unit,
    onOpen: (Long) -> Unit,
    onSort: (Sort) -> Unit,
    onRetry: () -> Unit,
    onMedia: (Media) -> Unit,
    modifier: Modifier = Modifier,
    onFilter: (MediaKind?) -> Unit = {},
    onJump: () -> Unit = {},
    onDetails: (Media) -> Unit = {},
    onConnection: () -> Unit = onSettings,
    onAnchorNotice: () -> Unit = {},
    onSearch: (String) -> Unit = {},
    onBackProgress: (Float) -> Unit = {},
) {
    val list = rememberLazyListState()
    var width by remember { mutableIntStateOf(0) }
    var previousWidth by remember { mutableIntStateOf(0) }
    val ready = state.active && state.directory != null && !state.busy
    var restored by remember(list, state.restore.serial, ready, width) { mutableStateOf(false) }
    LaunchedEffect(list, state.restore.serial, ready, width) {
        if (!ready || width == 0) return@LaunchedEffect
        val resized = previousWidth != 0 && previousWidth != width
        previousWidth = width
        if (resized) {
            onResize()
            return@LaunchedEffect
        }
        val restore = state.restore
        val index = restoreIndex(libraryKeys(state), state.albums, restore.key, restore.anchor)
        list.scrollToItem(index ?: 0, if (index != null && restore.width == width) restore.offset else 0)
        restored = true
    }

    val reportViewport by rememberUpdatedState {
        if (restored && !state.search.active) {
            list.visiblePosition(width)?.let { onViewport(it.key, it.offset, it.width) }
        }
    }
    LaunchedEffect(list, restored, width) {
        if (!restored) return@LaunchedEffect
        snapshotFlow { list.visiblePosition(width) }.sample(VIEWPORT_SAMPLE_MS).collect {
            // A queued sample can predate the final idle report. Always read the live row.
            reportViewport()
        }
    }
    LaunchedEffect(list, state.active) {
        if (!state.active) return@LaunchedEffect
        snapshotFlow { list.isScrollInProgress }.collect { scrolling ->
            if (!scrolling) reportViewport()
            onInteraction(scrolling)
        }
    }
    val back = {
        reportViewport()
        onBack()
    }
    PredictiveBackHandler(state.active && state.directory != null) { events ->
        try {
            events.collect { onBackProgress(it.progress) }
            back()
        } finally {
            onBackProgress(0f)
        }
    }
    // hasPrevious decides whether the subfolder rows are listed, so it restarts this too.
    LaunchedEffect(list, state.albums, state.subfolders.items, state.hasPrevious, restored, state.search.active) {
        if (!restored || state.search.active) return@LaunchedEffect
        val rows = subfolderRows(state.subfolders.items)
        snapshotFlow { list.layoutInfo.visibleItemsInfo.map { it.key } }.distinctUntilChanged()
            .collect { keys ->
                if (subfoldersShown(state) && rows.isNotEmpty()) {
                    if (keys.contains(folderRowKey(rows.last()))) onSubfolderPage(PageEdge.Next)
                    if (keys.contains(folderRowKey(rows.first()))) onSubfolderPage(PageEdge.Previous)
                }
                if (state.albums.isNotEmpty()) {
                    if (keys.contains(albumKey(state.albums.last()))) onPage(PageEdge.Next)
                    if (keys.contains(albumKey(state.albums.first()))) onPage(PageEdge.Previous)
                }
            }
    }

    Box(modifier.onSizeChanged { width = it.width }) {
        if (state.directory == null) {
            HomeScreen(state, directoryCover, onSettings, onOpen, onRetry, onConnection = onConnection)
        } else {
            FolderContent(
                state = state,
                thumbnail = thumbnail,
                directoryCover = directoryCover,
                list = list,
                onBack = back,
                onOpen = {
                    reportViewport()
                    onOpen(it)
                },
                onSort = onSort,
                onRetry = onRetry,
                onMedia = {
                    reportViewport()
                    onMedia(it)
                },
                onFilter = onFilter,
                onJump = onJump,
                onDetails = onDetails,
                onAnchorNotice = onAnchorNotice,
                onSearch = onSearch,
            )
        }
    }
}

private fun LazyListState.visiblePosition(width: Int): FolderPosition? {
    val row = layoutInfo.visibleItemsInfo.firstOrNull { isPositionKey(it.key.toString()) } ?: return null
    return FolderPosition(row.key.toString(), (-row.offset).coerceAtLeast(0), width)
}

@androidx.compose.ui.tooling.preview.Preview(showBackground = true, fontScale = 1.5f)
@Composable
private fun LibraryScreenPreview() {
    dev.vvideo.ui.theme.AppTheme {
        LibraryScreen(
            state = LibraryUiState(libraries = listOf(dev.vvideo.model.Library("preview", "家庭相册", 1, true))),
            thumbnail = { _, _, _ -> },
            directoryCover = { id, _ -> FolderArt(id) },
            onViewport = { _, _, _ -> }, onResize = {}, onInteraction = {}, onPage = {}, onSubfolderPage = {},
            onSettings = {}, onBack = {}, onOpen = {}, onSort = {}, onRetry = {}, onMedia = {},
        )
    }
}
