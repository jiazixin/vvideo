package dev.vvideo.feature.library

import dev.vvideo.data.library.FakeLibraryData
import dev.vvideo.data.library.LibraryError
import dev.vvideo.data.library.PageEdge
import dev.vvideo.data.library.remote.ServiceFailure
import dev.vvideo.data.settings.Connection
import dev.vvideo.model.Bookmark
import dev.vvideo.model.CaptureSource
import dev.vvideo.model.ChildrenPage
import dev.vvideo.model.Directory
import dev.vvideo.model.Library
import dev.vvideo.model.Media
import dev.vvideo.model.MediaKind
import dev.vvideo.model.MediaPage
import dev.vvideo.model.MediaStatus
import dev.vvideo.model.Sort
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.IOException
import java.util.Base64

@OptIn(ExperimentalCoroutinesApi::class)
class LibraryViewModelTest {
    private val dispatcher = StandardTestDispatcher()

    @Before fun setUp() {
        Dispatchers.setMain(dispatcher)
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
    }

    @Test
    fun authenticationFailureKeepsBookmarksAndBecomesDomainState() = runTest(dispatcher) {
        val data = FakeLibraryData().apply { fetchLibraries = { throw ServiceFailure(401, "unauthenticated") } }
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.connect(Connection("https://example.invalid", "fixture"))
        advanceUntilIdle()
        assertEquals(LibraryError.Unauthenticated(), vm.state.value.failure)
        assertTrue(vm.state.value.error)
        assertFalse(vm.state.value.busy)
        assertTrue(data.saved.isEmpty())
    }

    @Test
    fun aNewConnectionCancelsThePreviousRequest() = runTest(dispatcher) {
        var cancelled = false
        val data = FakeLibraryData().apply {
            fetchLibraries = {
                if (it.token == "old") {
                    try {
                        awaitCancellation()
                    } finally {
                        cancelled = true
                    }
                }
                listOf(Library("new", "New library", 1, true))
            }
        }
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.connect(Connection("https://example.invalid", "old"))
        dispatcher.scheduler.runCurrent()
        vm.connect(Connection("https://example.invalid", "new"))
        advanceUntilIdle()
        assertTrue(cancelled)
        assertEquals("new", vm.state.value.libraries.single().id)
        assertFalse(vm.state.value.error)
    }

    @Test
    fun unreadableBookmarkBecomesAnErrorStateAndDoesNotCrash() = runTest(dispatcher) {
        val data = object : FakeLibraryData() {
            override suspend fun bookmark(connectionId: String, directoryId: Long): Bookmark? =
                throw IOException("unreadable fixture database")
        }
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.open(1)
        advanceUntilIdle()
        assertTrue(vm.state.value.error)
        assertFalse(vm.state.value.busy)
        assertTrue(data.saved.isEmpty())
    }

    @Test
    fun subfolderOnlyParentRestoresAfterFastReturn() = checkReturn(
        FolderData(),
        "folder:3",
        returnDelay = 119,
    )

    @Test
    fun mixedParentRestoresSubfolderAfterSlowReturn() = checkReturn(
        FolderData(mediaCount = 20),
        "folder:3",
        returnDelay = 121,
    )

    @Test
    fun albumParentRestoresMediaRowAfterReturn() = checkReturn(
        FolderData(mediaCount = 20, listsChildren = false),
        "album:m10",
        returnDelay = 121,
    )

    private fun checkReturn(data: FolderData, key: String, returnDelay: Long) = runTest(dispatcher) {
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.open(1)
        runCurrent()
        assertTrue(libraryKeys(vm.state.value).indexOf(key) > 0)
        if (isFolderKey(key)) {
            vm.state.value.albums.lastOrNull()?.let { vm.reportViewport(albumKey(it), 18, 1080) }
        }
        vm.reportViewport(key, 57, 1080)
        vm.open(3)
        runCurrent()
        assertEquals(3L, vm.state.value.directory?.id)
        data.loadDelay = returnDelay
        vm.back()
        advanceTimeBy(120)
        runCurrent()
        assertEquals(returnDelay >= 120, vm.state.value.busy)
        advanceUntilIdle()
        assertEquals(1L, vm.state.value.directory?.id)
        assertRestored(vm, key)
        assertEquals(if (isFolderKey(key)) "" else "m10", vm.state.value.restore.anchor)
        val serial = vm.state.value.restore.serial
        vm.resume()
        assertEquals(serial + 1, vm.state.value.restore.serial)
        assertRestored(vm, key)
        if (key.startsWith(ALBUM_KEY_PREFIX)) {
            val saved = data.saved.last { it.directory == 1L && it.anchor.isNotEmpty() }
            val cursor = JSONObject(String(Base64.getUrlDecoder().decode(saved.fallback), Charsets.UTF_8))
            assertFalse(saved.fallback.contains('='))
            assertEquals(saved.anchor, cursor.getString("id"))
            assertEquals(1L, cursor.getLong("directory_id"))
        }
    }

    @Test
    fun backDuringSlowChildLoadKeepsTheParentAndCancelsTheReveal() = runTest(dispatcher) {
        val data = FolderData()
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.open(1)
        runCurrent()
        vm.reportViewport("folder:3", 57, 1080)
        data.loadDelay = 500
        vm.open(3)
        advanceTimeBy(120)
        runCurrent()
        assertEquals(3L, vm.state.value.directory?.id)
        assertTrue(vm.state.value.busy)
        vm.back()
        assertRestored(vm, "folder:3")
        vm.resume()
        advanceUntilIdle()
        assertEquals(listOf(1L, 3L), data.requests)
        assertEquals(1L, vm.state.value.directory?.id)
        assertFalse(vm.state.value.busy)
        assertRestored(vm, "folder:3")
    }

    @Test
    fun repeatedOpenBeforeRevealKeepsTheOriginalPositionForBack() = runTest(dispatcher) {
        val data = FolderData()
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.open(1)
        runCurrent()
        vm.reportViewport("folder:3", 57, 1080)
        data.loadDelay = 500
        vm.open(3)
        advanceTimeBy(50)
        vm.open(3)
        advanceTimeBy(120)
        runCurrent()
        assertEquals(3L, vm.state.value.directory?.id)
        assertTrue(vm.state.value.busy)
        vm.back()
        advanceUntilIdle()
        assertEquals(1L, vm.state.value.directory?.id)
        assertRestored(vm, "folder:3")
    }

    private fun assertRestored(vm: LibraryViewModel, key: String) {
        val restore = vm.state.value.restore
        assertEquals(key, restore.key)
        assertEquals(57, restore.offset)
        assertEquals(1080, restore.width)
    }

    @Test
    fun fastEmptyChildSkipsThePendingPage() = checkEmptyChild(119)

    @Test
    fun slowEmptyChildClearsBusyAfterReveal() = checkEmptyChild(121)

    private fun checkEmptyChild(duration: Long) = runTest(dispatcher) {
        val data = FolderData()
        val vm = LibraryViewModel(data, backgroundScope, dispatcher)
        vm.open(1)
        runCurrent()
        data.loadDelay = duration
        vm.open(3)
        advanceTimeBy(118)
        runCurrent()
        assertEquals(1L, vm.state.value.directory?.id)
        assertFalse(vm.state.value.busy)
        advanceTimeBy(2)
        runCurrent()
        assertEquals(3L, vm.state.value.directory?.id)
        assertEquals(duration > 120, vm.state.value.busy)
        advanceUntilIdle()
        val settled = vm.state.value
        assertEquals(3L, settled.directory?.id)
        assertFalse(settled.busy)
        assertFalse(settled.error)
        assertTrue(settled.albums.isEmpty())
        assertTrue(settled.subfolders.items.isEmpty())
    }

    private class FolderData(mediaCount: Int = 0, private val listsChildren: Boolean = true) : FakeLibraryData() {
        var loadDelay = 0L
        val requests = mutableListOf<Long>()
        private val parent = Directory(1, "lib", 0, "parent", 1)
        private val children = listOf(2L, 20L, 3L, 4L).map { Directory(it, "lib", 1, "child-$it", 1) }
        private val media = List(mediaCount) {
            Media(
                "m$it", "v", "lib", 1, "$it.mp4", MediaKind.Video, 1920, 1080, 0, 1000, 10, 0, 0,
                MediaStatus.Ready, "", CaptureSource.Unknown,
            )
        }

        override suspend fun bookmark(connectionId: String, directoryId: Long) =
            saved.lastOrNull { it.directory == directoryId }

        override suspend fun firstPage(
            connection: Connection,
            directoryId: Long,
            sort: Sort,
            saved: Bookmark?,
            kind: MediaKind?,
        ): MediaPage {
            requests += directoryId
            delay(loadDelay)
            val directory = if (directoryId == parent.id) parent else children.single { it.id == directoryId }
            return MediaPage(directory, if (directory == parent) media else emptyList(), "", "", "", true, true)
        }

        override suspend fun children(connection: Connection, directoryId: Long, cursor: String, edge: PageEdge) =
            ChildrenPage(if (directoryId == parent.id && listsChildren) children else emptyList(), "")
    }
}
