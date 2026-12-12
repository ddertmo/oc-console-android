package com.ddertmo.occonsole

import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import android.util.Base64
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "oc_console/installer",
        ).setMethodCallHandler { call, result ->
            if (call.method == "installApk") {
                val path = call.argument<String>("path")
                if (path.isNullOrBlank()) {
                    result.error("BAD_PATH", "No APK path provided.", null)
                    return@setMethodCallHandler
                }
                try {
                    val file = File(path)
                    verifyUpdateApk(file)
                    val uri = FileProvider.getUriForFile(
                        this,
                        "${packageName}.fileprovider",
                        file,
                    )
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(
                            uri,
                            "application/vnd.android.package-archive",
                        )
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("INSTALL_FAILED", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }
    }

    // NickBar-style pre-install verification: the downloaded APK must be
    // for this app, newer than the installed build, compatible with this
    // Android version, and signed by the same certificate as the
    // installed app. Runs before the system installer is opened.
    private fun verifyUpdateApk(file: File) {
        if (!file.exists() || file.length() <= 0L) {
            throw IOException("Update file is missing or empty.")
        }
        @Suppress("DEPRECATION")
        val flags = PackageManager.GET_SIGNING_CERTIFICATES
        val manager = packageManager
        val installed = manager.getPackageInfo(packageName, flags)
        val archive = manager.getPackageArchiveInfo(file.absolutePath, flags)
            ?: throw IOException("Downloaded file is not a valid APK.")
        if (archive.packageName != installed.packageName) {
            throw IOException("Update APK is for a different app.")
        }
        if (archive.longVersionCode <= installed.longVersionCode) {
            throw IOException("Update APK is not newer than the installed app.")
        }
        val minSdk = archive.applicationInfo?.minSdkVersion ?: Int.MAX_VALUE
        if (minSdk > Build.VERSION.SDK_INT) {
            throw IOException("Update requires a newer Android version.")
        }
        if (signerFingerprints(archive) != signerFingerprints(installed)) {
            throw IOException("Update signing certificate does not match the installed app.")
        }
    }

    private fun signerFingerprints(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        } ?: return emptySet()
        return signatures.map { signature ->
            Base64.encodeToString(signature.toByteArray(), Base64.NO_WRAP)
        }.toSet()
    }
}
