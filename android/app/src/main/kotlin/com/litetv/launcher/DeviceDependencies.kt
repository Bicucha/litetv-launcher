package com.litetv.launcher

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings

internal class DeviceDependencies(private val activity: Activity) {
    private val pm = activity.packageManager

    private fun packageInfo(name: String): PackageInfo? = try {
        @Suppress("DEPRECATION")
        pm.getPackageInfo(name, 0)
    } catch (_: PackageManager.NameNotFoundException) {
        null
    }

    fun report(): Map<String, Any?> {
        val packages = listOf(
            "com.android.vending", "com.google.android.gms", "com.google.android.gsf", "com.google.android.gsf.login",
            TrustedApk.aurora.packageName,
        )
        return mapOf(
            "api" to Build.VERSION.SDK_INT,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "model" to Build.MODEL,
            "freeBytes" to activity.filesDir.usableSpace,
            "packages" to packages.associateWith { name ->
                val info = packageInfo(name)
                if (info == null) null else mapOf(
                    "version" to (info.versionName ?: ""),
                    "firstInstalled" to info.firstInstallTime,
                    "updated" to info.lastUpdateTime,
                    "installedByLiteTv" to (installingPackage(name) == activity.packageName),
                )
            },
        )
    }

    fun showUpdates(): Boolean = activity.tryActivity(Intent(Settings.ACTION_DEVICE_INFO_SETTINGS))

    private fun installingPackage(name: String): String? = try {
        if (Build.VERSION.SDK_INT >= 30) {
            pm.getInstallSourceInfo(name).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            pm.getInstallerPackageName(name)
        }
    } catch (_: Exception) {
        null
    }

    fun removeIfUnchanged(args: Map<*, *>?): Boolean {
        val name = args?.get("package") as? String ?: return false
        if (name != TrustedApk.aurora.packageName) return false
        val added = (args["firstInstalled"] as? Number)?.toLong() ?: return false
        val updated = (args["updated"] as? Number)?.toLong() ?: return false
        val current = packageInfo(name) ?: return false
        if (current.firstInstallTime != added || current.lastUpdateTime != updated ||
            installingPackage(name) != activity.packageName) return false
        return activity.tryActivity(Intent(Intent.ACTION_DELETE, Uri.fromParts("package", name, null)))
    }
}