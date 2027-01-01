package io.github.ccch1mneyyy.dsh_app.phone

import java.time.ZoneId
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** Real Core -> SerialWorker -> captured display guard -> gate; platform drivers are test doubles. */
class PhoneDisplayExecutionTest {
    private val selection = PhoneDisplaySelection()
    private val cores = mutableListOf<PhoneCore>()
    private val queued = mutableListOf<() -> Boolean>()
    private var beforeDriver: () -> Unit = {}
    private var beforeSelect: (PhoneTasks, PhoneTasks.Owner) -> Unit = { _, _ -> }
    private var reads = 0

    private val driver = object : PhoneDriver {
        override val screen = PhoneScreen.MAIN
        override fun availability() = Availability(true)
        override fun foregroundPackage() = "example.fixture"
        override fun observe(detail: Boolean, image: Boolean): ScreenSnapshot {
            reads++
            return ScreenSnapshot("s1", "synthetic", "Fixture", "example.fixture")
        }
        override fun collect(screenId: String, listElementId: Int, maxPages: Int, until: String?): CollectResult = error("unused")
        override fun target(screenId: String, elementId: Int): TargetInfo? = error("unused")
        override fun perform(action: PhoneAction): ActionResult = error("unused")
        override fun open(target: PhoneAppIdentity): ActionResult = error("unused")
    }

    private fun core(task: PhoneTasks, preferBackground: Boolean = false, onShellMode: () -> Unit = {}): PhoneCore {
        val env = object : PhoneEnv {
            override fun enabled() = true
            override fun policies() = PhonePolicies()
            override fun isLocked() = false
            override fun gate() = object : UserGate {
                override fun confirm(request: ConfirmRequest) = Decision.DENY
                override fun handoff(reason: String, timeoutMs: Long) = HandoffResult.STOP
                override fun status(text: String?) = error("Core must keep its guard")
                override fun status(text: String?, ifCurrent: (() -> Unit) -> Boolean) {
                    // Same production scoping used by PhonePrompts, deferred like its overlay leaf.
                    val scoped = selection.scoped(task, ifCurrent)
                    queued += { selection.status(text, scoped) }
                }
            }
            override fun driver(screen: PhoneScreen): PhoneDriver { beforeDriver(); return this@PhoneDisplayExecutionTest.driver }
            override fun a11yState() = A11yState.CONNECTED
            override fun preferBackground() = preferBackground
            override fun backgroundUnavailable() = "unused"
            override fun system(): SystemApi = error("unused")
            override fun shellMode(): ShellMode { onShellMode(); return ShellMode.ORIGINAL }
            override fun zone() = ZoneId.of("UTC")
            override fun notifyFix(kind: String) {}
        }
        return PhoneCore(env, task, ActionLog(), onExecution = { owner ->
            beforeSelect(task, owner)
            selection.select(task, owner)?.let(selection::guard)
        }).also { cores += it }
    }

    @After fun close() { cores.forEach { it.worker.shutdown() } }

    @Test fun dndRoutesActionsToVirtualDisplayAndRefusesMainScreen() {
        val task = PhoneTasks()
        val core = core(task, preferBackground = true)
        val owner = (task.begin() as PhoneTasks.Begin.Go).owner
        fun screens(args: Map<String, Any?>) = (core.prepareCall("screen", args, owner) as Either.Right).value.screens
        assertEquals(PhoneScreen.BACKGROUND, core.lastObservedScreen())
        assertEquals(listOf(PhoneScreen.BACKGROUND), screens(emptyMap()))
        val background = listOf(PhoneScreen.BACKGROUND)
        val steps = listOf(mapOf("do" to "read"))
        fun routes(name: String, args: Map<String, Any?>) = (core.prepareCall(name, args, owner) as Either.Right).value.screens
        assertEquals(background, routes("key", mapOf("key" to "back")))
        assertEquals(background, routes("tap", mapOf("text" to "ok")))
        assertEquals(background, routes("run", mapOf("steps" to steps)))
        assertTrue(core.prepareCall("screen", mapOf("background" to false), owner) is Either.Left)
        assertTrue(core.prepareCall("run", mapOf("screen" to "main", "steps" to steps), owner) is Either.Left)
        assertTrue(core.prepareCall("open", mapOf("app" to "fixture", "background" to false), owner) is Either.Left)
        assertTrue(core.prepareCall("key", mapOf("key" to "back", "screen" to "s1"), owner) is Either.Left)
        assertTrue(core.prepareCall("intent", mapOf("kind" to "settings"), owner) is Either.Left)
        assertTrue(core.prepareCall(PhoneToolCatalog.ANDROID_SHELL, mapOf("command" to "am start test"), owner) is Either.Left)
        assertTrue(core.prepareCall(PhoneToolCatalog.SHELL, mapOf("command" to "am start test"), owner) is Either.Left)
        assertTrue(core.call("screen", mapOf("background" to false)).isError)
        assertEquals(0, reads)
        assertTrue(core.prepareCall("open", mapOf("url" to "https://example.org"), owner) is Either.Left)
    }

    @Test fun queuedStatusCannotReviveAfterAnotherActiveTaskSelection() {
        val a = PhoneTasks(); val b = PhoneTasks()
        val ca = core(a); val cb = core(b)
        assertFalse(ca.call("screen", emptyMap()).isError)
        assertFalse(cb.call("screen", emptyMap()).isError)
        assertTrue(a.isActive); assertTrue(b.isActive)
        assertFalse(queued[0]()); assertTrue(queued[1]())
        assertSame(b, selection.view()!!.task)
    }

    @Test fun dndRejectsShellBeforeRootRunner() {
        val task = PhoneTasks()
        var rootRunnerReached = false
        val core = core(task, preferBackground = true) { rootRunnerReached = true }

        assertTrue(core.call(PhoneToolCatalog.SHELL, mapOf("command" to "true")).isError)
        assertFalse(rootRunnerReached)
    }

    @Test fun dndInstallApkRoutesDirectlyToRootShellWithoutAScreenLease() {
        val task = PhoneTasks()
        var rootShellCalls = 0
        val core = core(task, preferBackground = true) { rootShellCalls++ }
        val owner = (task.begin() as PhoneTasks.Begin.Go).owner
        val args = mapOf("path" to "/sdcard/YunFanLocal/update.apk")
        val prepared = core.prepareCall(PhoneToolCatalog.INSTALL_APK, args, owner)
        assertTrue(prepared is Either.Right)
        assertEquals(emptyList<PhoneScreen>(), (prepared as Either.Right).value.screens)
        val result = core.call(PhoneToolCatalog.INSTALL_APK, args)
        assertTrue(result.isError)
        assertFalse(result.text.contains("不打扰模式"))
        assertEquals(1, rootShellCalls)
    }

    @Test fun installApkRejectsUnexpectedOrUnsafePathArgumentsBeforeRootShell() {
        val task = PhoneTasks()
        var rootShellCalls = 0
        val core = core(task, preferBackground = true) { rootShellCalls++ }
        val owner = (task.begin() as PhoneTasks.Begin.Go).owner

        for (args in listOf(
            mapOf<String, Any?>("path" to "/sdcard/app.apk", "command" to "id"),
            mapOf("path" to "/sdcard/a;id.apk"),
            mapOf("path" to 42),
            mapOf("path" to "/sdcard/app.apk", "timeoutMs" to "20000"),
        )) {
            assertTrue(core.prepareCall(PhoneToolCatalog.INSTALL_APK, args, owner) is Either.Left)
            assertTrue(core.call(PhoneToolCatalog.INSTALL_APK, args).isError)
        }
        assertEquals(0, rootShellCalls)
    }

    @Test fun abandonedBodyCannotCaptureNewASerialAtFirstSay() {
        val a = PhoneTasks(); val b = PhoneTasks()
        val cbOwner = (b.begin() as PhoneTasks.Begin.Go).owner
        val ca = core(a)
        beforeDriver = {
            val original = a.activeOwner()!!
            selection.select(b, cbOwner)
            selection.select(a, original)
            beforeDriver = {}
        }
        assertFalse(ca.call("screen", emptyMap()).isError)
        assertTrue(a.isActive)
        assertEquals(1, reads)
        assertFalse(queued.single()()) // A fresh guard at say() would incorrectly pass.
        assertNull(selection.view()!!.line)
    }

    @Test fun stopBetweenCoreCurrentCheckAndSelectionPreventsDriverEntry() {
        val task = PhoneTasks(); val core = core(task)
        beforeSelect = { t, _ -> t.stop("stop at selection") }
        assertTrue(core.call("screen", emptyMap()).isError)
        assertEquals(0, reads)
        assertTrue(queued.isEmpty())
        assertNull(selection.ticket())
    }
}
