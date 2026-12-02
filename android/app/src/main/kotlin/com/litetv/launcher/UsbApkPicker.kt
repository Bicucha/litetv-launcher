package com.litetv.launcher

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.Settings
import android.util.Log
import java.io.File
import java.util.concurrent.Executor

internal class UsbApkPicker(private val activity: Activity, private val worker: Executor) {
    private data class Volume(val label: String, val root: File)

    private var reply: ((Result<File?>) -> Unit)? = null
    private var permissionRequest: Int? = null
    private var english = false
    private var dialog: AlertDialog? = null

    fun open(english: Boolean, reply: (Result<File?>) -> Unit) {
        this.english = english
        this.reply = reply
        when {
            Build.VERSION.SDK_INT < 30 -> fail("no_picker")
            volumes().isEmpty() -> fail("usb_unavailable")
            hasAccess() -> showVolumes()
            else -> requestAccess()
        }
    }

    fun onActivityResult(request: Int): Boolean {
        if (request != APP_ACCESS_REQUEST && request != GENERAL_ACCESS_REQUEST) return false
        if (request == permissionRequest) {
            permissionRequest = null
            if (hasAccess()) showVolumes() else fail("storage_permission")
        }
        return true
    }

    fun close() {
        reply = null
        permissionRequest = null
        dialog?.dismiss()
        dialog = null
    }

    private fun t(ru: String, en: String) = if (english) en else ru

    private fun hasAccess() = Build.VERSION.SDK_INT >= 30 && Environment.isExternalStorageManager()

    private fun volumes(): List<Volume> {
        if (Build.VERSION.SDK_INT < 30) return emptyList()
        return activity.getSystemService(StorageManager::class.java)?.storageVolumes.orEmpty()
            .filter { it.isRemovable && it.state in listOf(Environment.MEDIA_MOUNTED, Environment.MEDIA_MOUNTED_READ_ONLY) }
            .mapNotNull { volume -> volume.directory?.let { Volume(volume.getDescription(activity), it) } }
            .distinctBy { it.root }
    }

    private fun requestAccess() {
        dialog = AlertDialog.Builder(activity, android.R.style.Theme_Material_Dialog_Alert)
            .setTitle(t("Доступ к USB", "USB access"))
            .setMessage(t(
                "На устройстве нет системного выбора файлов. Android предлагает «Доступ ко всем файлам». " +
                    "LiteTV использует его для просмотра папок съёмного накопителя и чтения выбранного APK.",
                "The system file picker is unavailable. Android offers All files access. " +
                    "LiteTV uses it to browse removable storage and read the APK you select."
            ))
            .setNegativeButton(android.R.string.cancel) { _, _ -> finish(Result.success(null)) }
            .setPositiveButton(t("Открыть разрешение Android", "Open Android permission")) { _, _ -> openSettings() }
            .setOnCancelListener { finish(Result.success(null)) }
            .show()
    }

    private fun openSettings() {
        val packageUri = Uri.fromParts("package", activity.packageName, null)
        val intents = listOf(
            Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, packageUri) to APP_ACCESS_REQUEST,
            Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION) to GENERAL_ACCESS_REQUEST,
        )
        for ((intent, request) in intents) {
            val handler = activity.packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
                .map { it.activityInfo }
                .firstOrNull { it.exported && it.enabled && it.applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM != 0 }
                ?: continue
            intent.setClassName(handler.packageName, handler.name)
            try {
                Log.i("LiteTVUsb", "settings handler=${handler.packageName}/${handler.name}")
                permissionRequest = request
                activity.startActivityForResult(intent, request)
                return
            } catch (_: ActivityNotFoundException) {
                permissionRequest = null
            } catch (_: SecurityException) {
                permissionRequest = null
            }
        }
        Log.i("LiteTVUsb", "no system file access settings handler")
        fail("storage_settings_unavailable")
    }

    private fun showVolumes() {
        val available = volumes()
        when (available.size) {
            0 -> fail("usb_unavailable")
            1 -> showFolder(available.single(), available.single().root)
            else -> showList(t("Съёмные накопители", "Removable storage"), available.map { it.label }, 0,
                { finish(Result.success(null)) }) { showFolder(available[it], available[it].root) }
        }
    }

    private fun showFolder(volume: Volume, directory: File, selected: File? = null) {
        if (!hasAccess()) {
            fail("storage_permission")
            return
        }
        worker.execute {
            val entries = runCatching {
                val root = volume.root.canonicalFile
                val folder = directory.canonicalFile
                check(folder == root || folder.path.startsWith(root.path + File.separator))
                folder.listFiles()?.filter { entry ->
                    !entry.name.startsWith('.') && entry.canonicalFile.parentFile == folder &&
                        (entry.isDirectory || entry.isFile && entry.extension.equals("apk", ignoreCase = true))
                }?.sortedWith(compareBy<File> { !it.isDirectory }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name })
            }.getOrNull()
            activity.runOnUiThread {
                if (reply == null || activity.isDestroyed || activity.isFinishing) return@runOnUiThread
                if (entries == null) {
                    fail("usb_unavailable")
                    return@runOnUiThread
                }
                val atRoot = directory == volume.root
                val back = {
                    if (atRoot) {
                        if (volumes().size == 1) finish(Result.success(null)) else showVolumes()
                    } else {
                        showFolder(volume, checkNotNull(directory.parentFile), directory)
                    }
                }
                val title = if (atRoot) volume.label else directory.name
                if (entries.isEmpty()) {
                    dialog = AlertDialog.Builder(activity, android.R.style.Theme_Material_Dialog_Alert)
                        .setTitle(title)
                        .setMessage(t("В этой папке нет APK и вложенных папок.", "This folder has no APKs or subfolders."))
                        .setPositiveButton(t("Назад", "Back")) { _, _ -> back() }
                        .setOnCancelListener { back() }
                        .show()
                } else {
                    showList(title, entries.map { if (it.isDirectory) it.name + "/" else it.name },
                        entries.indexOf(selected).coerceAtLeast(0), back) { index ->
                        val entry = entries[index]
                        if (entry.isDirectory) showFolder(volume, entry)
                        else finish(Result.success(entry))
                    }
                }
            }
        }
    }

    private fun showList(title: String, labels: List<String>, selected: Int, back: () -> Unit, choose: (Int) -> Unit) {
        dialog = AlertDialog.Builder(activity, android.R.style.Theme_Material_Dialog_Alert)
            .setTitle(title)
            .setItems(labels.toTypedArray()) { _, index -> choose(index) }
            .setNegativeButton(t("Назад", "Back")) { _, _ -> back() }
            .setOnCancelListener { back() }
            .show()
        dialog?.listView?.apply {
            selector = GradientDrawable().apply {
                setColor(Color.rgb(61, 81, 126))
                setStroke((2 * resources.displayMetrics.density).toInt(), Color.WHITE)
                cornerRadius = 6 * resources.displayMetrics.density
            }
            setSelection(selected)
            requestFocus()
        }
    }

    private fun fail(code: String) = finish(Result.failure(IllegalStateException(code)))

    private fun finish(result: Result<File?>) {
        val responder = reply
        close()
        responder?.invoke(result)
    }

    private companion object {
        const val APP_ACCESS_REQUEST = 7134
        const val GENERAL_ACCESS_REQUEST = 7136
    }
}
