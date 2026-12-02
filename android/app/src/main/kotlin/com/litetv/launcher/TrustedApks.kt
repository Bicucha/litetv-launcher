package com.litetv.launcher

import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import java.io.File
import java.net.URI
import java.security.MessageDigest
import java.util.zip.ZipFile
import javax.net.ssl.HttpsURLConnection

internal data class TrustedApk(
    val url: URI,
    val packageName: String,
    val version: String,
    val bytes: Long,
    val sha256: String,
    val certificate: String,
    val hosts: Set<String>,
) {
    companion object {
        val aurora = TrustedApk(
            URI("https://f-droid.org/repo/com.aurora.store_76.apk"),
            "com.aurora.store",
            "4.8.4",
            9_360_088,
            "fd9c75d90d0f4a7c132b9b4a5a2cf1992a45e03b8d8ff988b7dcfbc0db2c4d11",
            "5c83c7672b929955dc0a1db89a5e6ae4389e2eae7ec939956041694e5815f532",
            setOf("f-droid.org"),
        )
    }
}

internal class TrustedApks(
    private val packageManager: PackageManager,
    private val installer: ApkInstaller,
) {
    fun download(release: TrustedApk): Map<String, Any> {
        var url = release.url
        repeat(5) {
            if (url.scheme != "https" || url.host !in release.hosts ||
                url.userInfo != null || url.port !in listOf(-1, 443)) error("download_failed")
            val connection = try {
                url.toURL().openConnection() as HttpsURLConnection
            } catch (_: Exception) {
                error("download_failed")
            }
            try {
                connection.connectTimeout = 15_000
                connection.readTimeout = 20_000
                connection.instanceFollowRedirects = false
                connection.setRequestProperty("Accept-Encoding", "identity")
                val code = connection.responseCode
                if (code in 300..399) {
                    val location = connection.getHeaderField("Location") ?: error("download_failed")
                    url = url.resolve(location)
                } else {
                    if (code != 200) error("download_failed")
                    val size = connection.contentLengthLong
                    if (size >= 0 && size != release.bytes) error("verification_failed")
                    return connection.inputStream.use { stream ->
                        installer.stage(stream, release.bytes) { verify(it, release) }
                    }
                }
            } catch (exception: java.io.IOException) {
                error("download_failed")
            } finally {
                connection.disconnect()
            }
        }
        error("download_failed")
    }

    private fun verify(file: File, release: TrustedApk) {
        if (file.length() != release.bytes) error("verification_failed")
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { stream ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        if (hex(digest.digest()) != release.sha256) error("verification_failed")
        @Suppress("DEPRECATION")
        val pkg = packageManager.getPackageArchiveInfo(file.path, signaturesFlag) ?: error("verification_failed")
        if (pkg.packageName != release.packageName || pkg.versionName != release.version || !matchesSigner(pkg, release)) {
            error("verification_failed")
        }
        if ((pkg.applicationInfo?.minSdkVersion ?: Int.MAX_VALUE) > Build.VERSION.SDK_INT) error("incompatible")
        ZipFile(file).use { zip ->
            val requiredPrefix = Build.SUPPORTED_ABIS.map { "lib/$it/" }
            val nativeEntries = zip.entries().asSequence().filter { it.name.startsWith("lib/") && it.name.endsWith(".so") }
            var native = false
            var supported = false
            for (entry in nativeEntries) {
                native = true
                if (requiredPrefix.any(entry.name::startsWith)) {
                    supported = true
                    break
                }
            }
            if (native && !supported) error("incompatible")
        }
    }

    private fun matchesSigner(info: PackageInfo, release: TrustedApk): Boolean {
        @Suppress("DEPRECATION")
        val currentSigners = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
        return currentSigners?.singleOrNull()?.let {
            hex(MessageDigest.getInstance("SHA-256").digest(it.toByteArray())) == release.certificate
        } ?: false
    }

    private fun hex(value: ByteArray) = value.joinToString("") { "%02x".format(it) }

    private val signaturesFlag: Int
        @Suppress("DEPRECATION")
        get() = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
}