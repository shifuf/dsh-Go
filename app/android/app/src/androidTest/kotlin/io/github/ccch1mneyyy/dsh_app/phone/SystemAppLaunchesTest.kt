package io.github.ccch1mneyyy.dsh_app.phone

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.test.InstrumentationTestCase

class SystemAppLaunchesTestActivity : Activity()

/** Real PM resolution for an app that hides its launcher alias and retains an exported MAIN. */
@Suppress("DEPRECATION")
class SystemAppLaunchesTest : InstrumentationTestCase() {
    fun testDisabledLauncherStillResolvesExportedMainActivity() {
        val context = instrumentation.context
        val pm = context.packageManager
        val pkg = context.packageName
        assertNull(pm.getLaunchIntentForPackage(pkg))
        val intent = SystemAppLaunches.intent(pm, pkg)
        assertNotNull(intent)
        assertEquals(Intent.ACTION_MAIN, intent!!.action)
        assertEquals(pkg, intent.component!!.packageName)
        assertEquals(SystemAppLaunchesTestActivity::class.java.name, intent.component!!.className)
        val activity = pm.resolveActivity(intent, 0)!!.activityInfo
        assertTrue(activity.exported)
        assertTrue(activity.enabled)
        assertEquals(pm.getApplicationInfo(pkg, 0).uid, SystemAppLaunches.handler(pm, activity)!!.uid)
        assertEquals(1, SystemAppLaunches.mainActivities(pm, pkg).size)
    }

    fun testHiddenLauncherStillResolvesForSkydiveLaunch() {
        val context = instrumentation.context
        val pm = context.packageManager
        val intent = SystemAppLaunches.intent(pm, context.packageName)
        assertNotNull(intent)
        assertEquals(
            SystemAppLaunchesTestActivity::class.java.name,
            intent!!.component!!.className,
        )
    }

    fun testPackageWithoutAnEntryRemainsUnlaunchable() {
        val context = instrumentation.context
        val pm = context.packageManager
        val component = ComponentName(context, SystemAppLaunchesTestActivity::class.java)
        val original = pm.getComponentEnabledSetting(component)
        try {
            pm.setComponentEnabledSetting(component, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
            assertNull(SystemAppLaunches.intent(pm, context.packageName))
            assertTrue(SystemAppLaunches.mainActivities(pm, context.packageName).isEmpty())
        } finally {
            pm.setComponentEnabledSetting(component, original, PackageManager.DONT_KILL_APP)
        }
        assertNull(SystemAppLaunches.intent(pm, "io.github.ccch1mneyyy.dsh_app.missing"))
    }
}
