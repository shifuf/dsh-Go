package io.github.ccch1mneyyy.dsh_app.phone

import android.content.ComponentName
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager

internal object SystemAppLaunches {
    fun mainActivities(pm: PackageManager, packageName: String? = null) =
        pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).setPackage(packageName), 0)
            .filter { (packageName == null || it.activityInfo?.packageName == packageName) &&
                handler(pm, it.activityInfo) != null }

    fun intent(pm: PackageManager, packageName: String): Intent? {
        pm.getLaunchIntentForPackage(packageName)?.let { return it }
        // Apps can hide their launcher alias while keeping an exported MAIN activity.
        val activity = mainActivities(pm, packageName).firstOrNull()?.activityInfo ?: return null
        return Intent(Intent.ACTION_MAIN).setPackage(packageName)
            .setComponent(ComponentName(packageName, activity.name))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
    }

    fun handler(pm: PackageManager, info: ActivityInfo?): SystemHandler? {
        if (info == null || !info.exported) return null
        val application = info.applicationInfo ?: return null
        val pkg = info.packageName ?: return null
        val component = info.name ?: return null
        if (!application.enabled || application.packageName != pkg) return null
        val enabled = SystemHandlers.componentEnabled(info.enabled) {
            pm.getComponentEnabledSetting(ComponentName(pkg, component))
        }
        if (!enabled) return null
        return SystemHandler(pkg, component, application.uid)
    }
}
