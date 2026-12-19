package com.example.unikm

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// Fragment-based so local_auth can query biometrics for database unlock.
class MainActivity : FlutterFragmentActivity() {
    companion object {
        // UniKM 1.3.0 and older. Their signing key is lost, so from 1.4.0 the
        // app has its own ID and installs beside them instead of over them.
        private const val OLD_APP_ID = "com.example.unikm"
    }

    @Suppress("DEPRECATION")
    private fun isOldAppInstalled() = try {
        packageManager.getPackageInfo(OLD_APP_ID, 0)
        true
    } catch (error: PackageManager.NameNotFoundException) {
        false
    }

    // A pick of the old app's export, waiting on the system's file picker.
    private var pendingExportPick: MethodChannel.Result? = null

    private val exportPicker =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { picked ->
            val result = pendingExportPick ?: return@registerForActivityResult
            pendingExportPick = null
            val uri = picked.data?.data
            if (picked.resultCode != RESULT_OK || uri == null) {
                result.success(null)
                return@registerForActivityResult
            }
            // Off the main thread: an export can be large.
            Thread {
                val copy = try {
                    copyPickedFile(uri)
                } catch (error: Exception) {
                    null
                }
                runOnUiThread {
                    if (copy == null) {
                        result.error("copy_failed", "Couldn't read the chosen file.", null)
                    } else {
                        result.success(copy.path)
                    }
                }
            }.start()
        }

    // Opens the system's file picker in the phone's own Download folder: its
    // Downloads shortcut doesn't list files another app wrote into a
    // subfolder, like the old app's export.
    private fun pickExport(result: MethodChannel.Result) {
        if (pendingExportPick != null) {
            result.error("in_progress", "A file pick is already open.", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            intent.putExtra(
                DocumentsContract.EXTRA_INITIAL_URI,
                DocumentsContract.buildDocumentUri(
                    "com.android.externalstorage.documents",
                    "primary:Download",
                ),
            )
        }
        pendingExportPick = result
        try {
            exportPicker.launch(intent)
        } catch (error: ActivityNotFoundException) {
            pendingExportPick = null
            result.error("no_picker", "No file picker found.", null)
        }
    }

    // A copy in the app's cache under the file's own name: the import tells
    // formats apart by extension.
    private fun copyPickedFile(uri: Uri): File {
        val name = contentResolver
            .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
            ?.substringAfterLast('/')
            ?.takeIf { it.isNotBlank() }
            ?: "UniKM export.db"
        val folder = File(cacheDir, "old_app_export").apply {
            deleteRecursively()
            mkdirs()
        }
        val target = File(folder, name)
        contentResolver.openInputStream(uri)!!.use { input ->
            target.outputStream().use { output -> input.copyTo(output) }
        }
        return target
    }

    // The old app's uninstall, waiting on the system's confirmation.
    private var pendingUninstall: MethodChannel.Result? = null

    private val oldAppUninstaller =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            val result = pendingUninstall ?: return@registerForActivityResult
            pendingUninstall = null
            result.success(!isOldAppInstalled())
        }

    // Asks the system to uninstall the old app, which confirms with the user
    // first, and answers whether it's gone. Where that can't open, the old
    // app's App info page does, with its own Uninstall button.
    private fun uninstallOldApp(result: MethodChannel.Result) {
        if (pendingUninstall != null) {
            result.error("in_progress", "An uninstall is already open.", null)
            return
        }
        val oldApp = Uri.parse("package:$OLD_APP_ID")
        @Suppress("DEPRECATION")
        val intent = Intent(Intent.ACTION_UNINSTALL_PACKAGE, oldApp)
            .putExtra(Intent.EXTRA_RETURN_RESULT, true)
        pendingUninstall = result
        try {
            oldAppUninstaller.launch(intent)
        } catch (error: ActivityNotFoundException) {
            pendingUninstall = null
            try {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, oldApp))
                result.success(false)
            } catch (error: ActivityNotFoundException) {
                result.error("no_uninstaller", "Couldn't open the uninstaller.", null)
            }
        }
    }

    // An update waiting on the "install unknown apps" setting.
    private var pendingInstall: Pair<File, MethodChannel.Result>? = null

    // That settings screen always reports cancelled, so the permission is
    // checked again once the user comes back.
    private val unknownAppSourcesSettings =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            val (apk, result) = pendingInstall ?: return@registerForActivityResult
            pendingInstall = null
            if (canInstallPackages()) {
                openPackageInstaller(apk, result)
            } else {
                result.error(
                    "permission_denied",
                    "Allow UniKM to install unknown apps to install updates.",
                    null,
                )
            }
        }

    private fun canInstallPackages() =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            packageManager.canRequestPackageInstalls()

    private fun installApk(filePath: String?, result: MethodChannel.Result) {
        val apk = filePath?.let(::File)
        if (apk == null || !apk.isFile) {
            result.error("file_not_found", "Update package not found: $filePath", null)
            return
        }
        if (canInstallPackages()) {
            openPackageInstaller(apk, result)
            return
        }
        if (pendingInstall != null) {
            result.error("in_progress", "An update install is already waiting.", null)
            return
        }
        pendingInstall = apk to result
        try {
            unknownAppSourcesSettings.launch(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                ),
            )
        } catch (error: ActivityNotFoundException) {
            pendingInstall = null
            result.error("permission_denied", "Couldn't open the install permission settings.", null)
        }
    }

    // Hands the APK to the system installer, which replaces this app.
    private fun openPackageInstaller(apk: File, result: MethodChannel.Result) {
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", apk)
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            result.success(null)
        } catch (error: Exception) {
            result.error("install_failed", error.message, null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unikm/deadline_reminders")
            .setMethodCallHandler { call, result ->
                if (call.method != "replace") {
                    result.notImplemented()
                } else {
                    try {
                        @Suppress("UNCHECKED_CAST")
                        val records = call.arguments as List<Map<String, Any?>>
                        DeadlineReminderReceiver.replace(applicationContext, records)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("schedule_failed", error.message, null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unikm/privacy")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Keeps the app out of screenshots and the recent-apps preview.
                    "setSecure" -> {
                        if (call.arguments == true) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                    // Copies a key that clipboard previews and keyboards hide (Android 13+).
                    "copySensitive" -> {
                        val clip = ClipData.newPlainText("", call.argument<String>("text"))
                        clip.description.extras = PersistableBundle().apply {
                            putBoolean("android.content.extra.IS_SENSITIVE", true)
                        }
                        getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
                        // The app clears it once it expires.
                        result.success(false)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unikm/old_app")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isInstalled" -> result.success(isOldAppInstalled())
                    // Opens the old app, so its library can be exported.
                    "open" -> {
                        val launch = packageManager.getLaunchIntentForPackage(OLD_APP_ID)
                        if (launch == null) {
                            result.success(false)
                        } else {
                            startActivity(launch)
                            result.success(true)
                        }
                    }
                    "pickExport" -> pickExport(result)
                    "uninstall" -> uninstallOldApp(result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unikm/installer")
            .setMethodCallHandler { call, result ->
                if (call.method == "installApk") {
                    installApk(call.argument<String>("filePath"), result)
                } else {
                    result.notImplemented()
                }
            }
    }
}
