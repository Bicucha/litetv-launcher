package com.litetv.launcher

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Executors

internal class ApkInstaller(private val activity: Activity) {
    private val directory = File(activity.cacheDir, "apk-preview")
    private val worker = Executors.newSingleThreadExecutor()
    private val usbPicker = UsbApkPicker(activity, worker)
    private var pickerResult: MethodChannel.Result? = null
    private var pickerRequest: Int? = null

    fun pick(result: MethodChannel.Result, english: Boolean) {
        if (pickerResult != null) {
            result.error("busy", null, null)
            return
        }
        pickerResult = result
        val pickers = listOf(
            Intent.ACTION_OPEN_DOCUMENT to PICK_DOCUMENT,
            Intent.ACTION_GET_CONTENT to PICK_CONTENT,
        )
        for ((action, request) in pickers) {
            val mime = if (action == Intent.ACTION_OPEN_DOCUMENT) "*/*" else "application/vnd.android.package-archive"
            val intent = Intent(action).addCategory(Intent.CATEGORY_OPENABLE).setType(mime)
            pickerRequest = request
            try {
                activity.startActivityForResult(intent, request)
                return
            } catch (_: android.content.ActivityNotFoundException) {
                pickerRequest = null
            } catch (_: SecurityException) {
                pickerRequest = null
            }
        }
        usbPicker.open(english) { selection ->
            if (pickerResult !== result) return@open
            pickerResult = null
            selection.fold(
                onSuccess = { file ->
                    if (file == null) result.success(null)
                    else run(result) {
                        if (!file.extension.equals("apk", ignoreCase = true) || file.canonicalFile != file.absoluteFile) {
                            error("invalid_apk")
                        }
                        file.inputStream().use { stage(it) }
                    }
                },
                onFailure = { result.error(it.message ?: "read_failed", null, null) },
            )
        }
    }

    fun onActivityResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        if (usbPicker.onActivityResult(code)) return true
        if (code != PICK_DOCUMENT && code != PICK_CONTENT) return false
        if (pickerRequest != code) return true
        pickerRequest = null
        val result = pickerResult ?: return true
        pickerResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        run(result) {
            activity.contentResolver.openInputStream(uri)?.use { stage(it) } ?: error("read_failed")
        }
        return true
    }

    fun canInstall(): Boolean =
        Build.VERSION.SDK_INT < 26 || activity.packageManager.canRequestPackageInstalls()

    fun openPermission(): Boolean = Build.VERSION.SDK_INT >= 26 && activity.tryActivity(
        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", activity.packageName, null))
    )

    fun start(token: String, result: MethodChannel.Result) {
        if (!canInstall()) {
            result.error("permission", null, null)
            return
        }
        run(result) {
            val file = checkedFile(token)
            val installer = activity.packageManager.packageInstaller
            val id = installer.createSession(PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setSize(file.length())
                if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            })
            try {
                installer.openSession(id).use { session ->
                    file.inputStream().use { input ->
                        session.openWrite("base.apk", 0, file.length()).use { output ->
                            input.copyTo(output)
                            session.fsync(output)
                        }
                    }
                    val callback = Intent(activity, ApkInstallReceiver::class.java)
                        .setAction("com.litetv.launcher.PACKAGE_RESULT")
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val sender = PendingIntent.getBroadcast(activity, id, callback, flags).intentSender
                    activity.getSharedPreferences(INSTALL_STATE, Context.MODE_PRIVATE).edit()
                        .putInt("session", id).putString("status", "installing").commit()
                    session.commit(sender)
                }
                file.delete()
                id
            } catch (exception: Exception) {
                runCatching { installer.abandonSession(id) }
                activity.getSharedPreferences(INSTALL_STATE, Context.MODE_PRIVATE).edit()
                    .putString("status", "failed").apply()
                throw exception
            }
        }
    }

    fun status(): String? = activity.getSharedPreferences(INSTALL_STATE, Context.MODE_PRIVATE).getString("status", null)

    fun discard(token: String) {
        if (TOKEN.matches(token)) File(directory, token).delete()
    }

    fun close() {
        usbPicker.close()
        pickerRequest = null
        pickerResult = null
        worker.shutdown()
    }

    private fun checkedFile(token: String): File {
        if (!TOKEN.matches(token)) error("invalid_apk")
        return File(directory, token).takeIf(File::isFile) ?: error("expired_apk")
    }

    internal fun stage(source: InputStream, maxBytes: Long = 1_073_741_824L, validate: ((File) -> Unit)? = null): Map<String, Any> {
        if (!directory.isDirectory && !directory.mkdirs()) error("read_failed")
        val old = System.currentTimeMillis() - 86_400_000
        directory.listFiles()?.filter { TOKEN.matches(it.name) && it.lastModified() < old }?.forEach { it.delete() }
        val file = File(directory, "${UUID.randomUUID()}.apk")
        try {
            file.outputStream().use { output ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > maxBytes) error("file_too_large")
                    output.write(buffer, 0, read)
                }
            }
            validate?.invoke(file)
            val pm = activity.packageManager
            val pkg = pm.getPackageArchiveInfo(file.path, 0) ?: error("invalid_apk")
            val info = pkg.applicationInfo
            info?.sourceDir = file.path
            info?.publicSourceDir = file.path
            return mapOf(
                "token" to file.name,
                "name" to (info?.loadLabel(pm)?.toString() ?: pkg.packageName),
                "package" to pkg.packageName,
                "version" to pkg.versionName.orEmpty(),
                "bytes" to file.length(),
            )
        } catch (exception: Exception) {
            file.delete()
            throw exception
        }
    }

    internal fun run(result: MethodChannel.Result, task: () -> Any?) {
        worker.execute {
            try {
                val value = task()
                activity.runOnUiThread { result.success(value) }
            } catch (exception: Exception) {
                val code = exception.message?.takeIf {
                    it in setOf("invalid_apk", "read_failed", "file_too_large", "expired_apk", "verification_failed", "download_failed", "incompatible")
                } ?: "install_failed"
                activity.runOnUiThread { result.error(code, null, null) }
            }
        }
    }

    companion object {
        private const val PICK_DOCUMENT = 7120
        private const val PICK_CONTENT = 7135
        private val TOKEN = Regex("[0-9a-f-]{36}\\.apk")
    }
}

private const val INSTALL_STATE = "litetv_install_state"

class ApkInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val state = context.getSharedPreferences(INSTALL_STATE, Context.MODE_PRIVATE)
        if (intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) != state.getInt("session", -2)) return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @Suppress("DEPRECATION")
            val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            if (confirm != null) {
                try {
                    context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    return
                } catch (_: RuntimeException) {
                    // Show the failure in LiteTV when the user returns.
                }
            }
        }
        val message = when (status) {
            PackageInstaller.STATUS_SUCCESS -> "installed"
            PackageInstaller.STATUS_FAILURE_ABORTED -> "cancelled"
            PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked"
            PackageInstaller.STATUS_FAILURE_CONFLICT -> "conflict"
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "incompatible"
            PackageInstaller.STATUS_FAILURE_STORAGE -> "storage"
            else -> "failed"
        }
        state.edit().putString("status", message).apply()
    }
}