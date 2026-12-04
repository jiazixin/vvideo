package dev.vvideo

import androidx.lifecycle.ViewModelProvider
import androidx.media3.common.util.UnstableApi
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import dev.vvideo.app.MainActivity
import dev.vvideo.app.MediaApplication
import dev.vvideo.data.library.ChildrenWindow
import dev.vvideo.data.library.PageEdge
import dev.vvideo.feature.library.LibraryViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.regex.Pattern
import kotlin.math.abs

@UnstableApi
@RunWith(AndroidJUnit4::class)
class UiRedesignDeviceTest {
    @Test
    fun foldersReverseSettingsAndSystemBack() = deviceTest {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val app = instrumentation.targetContext.applicationContext as MediaApplication
        withTimeout(15000) { app.ready.first { it } }
        val secret = withContext(Dispatchers.IO) {
            JSONObject(
                File(
                    app.filesDir,
                    "validation.json",
                ).readText(),
            )
        }
        app.graph.settings.connect("http://127.0.0.1:19090", secret.getString("token"))
        val c = app.graph.settings.connection.first()
        val api = app.graph.api
        val root = api.libraries(c).first().directoryId
        val folders = api.children(c, root).items
        val wide = folders.first { it.name == "wide" }.id
        val window = ChildrenWindow()
        window.reset(api.children(c, wide))
        while (window.next.isNotEmpty()) {
            window.add(api.children(c, wide, window.next), PageEdge.Next)
            assertTrue(window.items.size <= 300)
        }
        assertEquals("folder-0449", window.items.last().name)
        while (window.previous.isNotEmpty()) {
            window.add(api.children(c, wide, window.previous, PageEdge.Previous), PageEdge.Previous)
            assertTrue(window.items.size <= 300)
        }
        assertEquals("folder-0000", window.items.first().name)
        instrumentation.uiAutomation.executeShellCommand("am start -n dev.vvideo/dev.vvideo.app.MainActivity")
            .close()
        var activity: MainActivity? = null
        withTimeout(10000) {
            while (activity == null) {
                withContext(Dispatchers.Main) {
                    activity = ActivityLifecycleMonitorRegistry.getInstance()
                        .getActivitiesInStage(Stage.RESUMED).filterIsInstance<MainActivity>()
                        .firstOrNull()
                }
                delay(50)
            }
        }
        val a = checkNotNull(activity)
        lateinit var vm: LibraryViewModel
        withContext(Dispatchers.Main) {
            vm = ViewModelProvider(a)[LibraryViewModel::class.java]
            vm.connect(c)
        }
        // The first composition still has to consume the authenticated connection.
        // Wait for initialization before driving the VM, so it cannot cancel open().
        withTimeout(15000) { vm.state.first { it.libraries.isNotEmpty() && !it.busy } }
        withContext(Dispatchers.Main) { vm.open(wide) }
        withTimeout(10000) { vm.state.first { !it.busy && it.directory?.id == wide } }
        val device = UiDevice.getInstance(instrumentation)
        assertTrue(device.wait(Until.hasObject(By.text("folder-0000")), 5000))
        val x = device.displayWidth / 2
        device.swipe(x, device.displayHeight * 4 / 5, x, device.displayHeight / 3, 40)
        device.waitForIdle()
        val child = device.findObjects(By.text(Pattern.compile("folder-[0-9]+"))).minBy {
            abs(it.visibleBounds.centerY() - device.displayHeight / 2)
        }
        val name = child.text
        val before = child.visibleBounds.centerY()
        assertFalse(device.hasObject(By.text("folder-0000")))
        child.click()
        assertTrue(device.wait(Until.hasObject(By.text("这里还没有媒体")), 5000))
        device.pressBack()
        withTimeout(5000) {
            while (device.findObject(By.text(name))?.visibleBounds?.centerY() != before) delay(30)
        }
        device.pressBack()
        withTimeout(5000) { vm.state.first { !it.busy && it.directory?.id == root } }
        device.pressBack()
        checkNotNull(device.wait(Until.findObject(By.desc("设置")), 5000)).click()
        assertTrue(device.wait(Until.hasObject(By.textStartsWith("已连接 ·")), 10000))
        device.pressBack()
        assertTrue(device.wait(Until.hasObject(By.desc("设置")), 5000))
        assertFalse(device.hasObject(By.text("最近浏览")))
        withContext(Dispatchers.Main) { a.finish() }
    }
}
