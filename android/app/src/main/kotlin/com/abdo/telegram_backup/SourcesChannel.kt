package com.abdo.telegram_backup

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.app.PendingIntent
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.Executors
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * Reads what is on the phone for the Dart side: media from MediaStore and
 * installed apps through PackageManager. No root anywhere.
 */
class SourcesChannel(private val ctx: Context) : MethodChannel.MethodCallHandler {

    companion object {
        const val NAME = "tb/sources"
        private const val BUF = 256 * 1024
        private var wakeLock: PowerManager.WakeLock? = null
    }

    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    // MediaStore with tens of thousands of rows must never run on the UI
    // thread, or Android shows "app isn't responding" on the first open.
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        io.execute {
            try {
                val value = handle(call)
                main.post { result.success(value) }
            } catch (t: Throwable) {
                main.post { result.error("sources_error", t.message ?: t.toString(), null) }
            }
        }
    }

    private fun handle(call: MethodCall): Any? = when (call.method) {
        "deviceInfo" -> deviceInfo()
        "counts" -> counts()
        "listMedia" -> listMedia(call.argument<String>("kind") ?: "images")
        "listApps" -> listApps()
        "probeApkRead" -> probeApkRead()
        "exportApk" -> exportApk(call.argument<String>("package") ?: "")
        "exportMedia" -> exportMedia(
            call.argument<String>("kind") ?: "images",
            (call.argument<Number>("id") ?: 0).toLong()
        )
        "startService" -> {
            UploadService.start(
                ctx,
                call.argument<String>("title") ?: "نسخة تيليجرام",
                call.argument<String>("text") ?: ""
            )
            true
        }
        "updateService" -> {
            UploadService.update(
                ctx,
                call.argument<String>("title") ?: "نسخة تيليجرام",
                call.argument<String>("text") ?: ""
            )
            true
        }
        "stopService" -> {
            UploadService.stop(ctx)
            true
        }
        "saveToMediaStore" -> saveToMediaStore(
            call.argument<String>("kind") ?: "images",
            call.argument<String>("path") ?: "",
            call.argument<String>("name") ?: "file",
            (call.argument<Number>("mtime") ?: 0).toLong()
        )
        "installApks" -> installApks(call.argument<String>("path") ?: "")
        "networkType" -> networkType()
        "acquireWakeLock" -> {
            acquireWakeLock()
            true
        }
        "releaseWakeLock" -> {
            releaseWakeLock()
            true
        }
        "deleteExport" -> {
            val p = call.argument<String>("path")
            if (p != null) File(p).delete()
            true
        }
        "saveRecord" -> saveRecord(
            call.argument<String>("json") ?: "",
            call.argument<String>("name") ?: "telegram-backup-record.json",
        )
        "sha256" -> sha256(call.argument<String>("path") ?: "")
        "readRecord" -> readRecord(
            call.argument<String>("name") ?: "telegram-backup-record.json",
        )
        else -> throw IllegalArgumentException("unknown method " + call.method)
    }

    // -------------------------------------------------------------- restore

    /**
     * Writes a restored file into MediaStore so the gallery, the music player
     * and every other app can see it. On Android 10+ the row is inserted as
     * pending, filled, then published - that is what makes it appear.
     */
    private fun saveToMediaStore(kind: String, path: String, name: String, mtime: Long): Map<String, Any?> {
        val src = File(path)
        if (!src.exists()) return mapOf("error" to "missing")
        val collection = when (kind) {
            "videos" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }
        val relative = when (kind) {
            "videos" -> Environment.DIRECTORY_MOVIES
            "audio" -> Environment.DIRECTORY_MUSIC
            else -> Environment.DIRECTORY_PICTURES
        }
        val fallbackMime = when (kind) {
            "videos" -> "video/mp4"
            "audio" -> "audio/mpeg"
            else -> "image/jpeg"
        }
        val ext = name.substringAfterLast('.', "").lowercase()
        val mime = android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: fallbackMime

        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relative + "/TelegramBackup")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = ctx.contentResolver.insert(collection, values)
                ?: return mapOf("error" to "insert_failed")
            try {
                ctx.contentResolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(src).use { it.copyTo(out, BUF) }
                } ?: return mapOf("error" to "open_failed")
                val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                ctx.contentResolver.update(uri, done, null, null)
            } catch (t: Throwable) {
                try {
                    ctx.contentResolver.delete(uri, null, null)
                } catch (ignored: Throwable) {
                }
                return mapOf("error" to "write_failed", "message" to t.message)
            }
            return mapOf("path" to uri.toString())
        }

        @Suppress("DEPRECATION")
        val dir = File(Environment.getExternalStoragePublicDirectory(relative), "TelegramBackup")
        if (!dir.exists() && !dir.mkdirs()) return mapOf("error" to "no_dir")
        val out = File(dir, name)
        try {
            FileInputStream(src).use { input ->
                out.outputStream().use { o -> input.copyTo(o, BUF) }
            }
        } catch (t: Throwable) {
            return mapOf("error" to "write_failed", "message" to t.message)
        }
        MediaScannerConnection.scanFile(ctx, arrayOf(out.absolutePath), null, null)
        return mapOf("path" to out.absolutePath)
    }

    /**
     * Installs a .apks (base APK plus its splits) as one app through
     * PackageInstaller. Android shows its own "allow installs from this app"
     * prompt the first time.
     */
    private fun installApks(path: String): Map<String, Any?> {
        val zip = File(path)
        if (!zip.exists()) return mapOf("error" to "missing")
        val dir = File(ctx.cacheDir, "apk-install").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val apks = ArrayList<File>()
        try {
            ZipInputStream(zip.inputStream().buffered()).use { zis ->
                while (true) {
                    val entry = zis.nextEntry ?: break
                    if (entry.isDirectory) continue
                    val fileName = File(entry.name).name
                    if (!fileName.endsWith(".apk", true)) continue
                    val out = File(dir, fileName)
                    out.outputStream().use { os -> zis.copyTo(os, BUF) }
                    apks.add(out)
                }
            }
        } catch (t: Throwable) {
            return mapOf("error" to "unzip_failed", "message" to t.message)
        }
        if (apks.isEmpty()) return mapOf("error" to "no_apk")
        val installer = ctx.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        return try {
            val sessionId = installer.createSession(params)
            installer.openSession(sessionId).use { session ->
                for (apk in apks) {
                    session.openWrite(apk.name, 0, apk.length()).use { out ->
                        FileInputStream(apk).use { it.copyTo(out, BUF) }
                        session.fsync(out)
                    }
                }
                val intent = Intent(ctx, InstallResultReceiver::class.java)
                    .setAction(InstallResultReceiver.ACTION)
                val pi = PendingIntent.getBroadcast(
                    ctx, sessionId, intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                )
                session.commit(pi.intentSender)
            }
            mapOf("ok" to true, "parts" to apks.size)
        } catch (t: Throwable) {
            mapOf("error" to "install_failed", "message" to t.message)
        }
    }

    // --------------------------------------------------------- run plumbing

    /**
     * "wifi" also covers ethernet; "mobile" is what the Wi-Fi-only switch
     * refuses to upload on.
     */
    /**
     * The upload record as JSON in the public Downloads folder, so it survives
     * an uninstall. Android 10+ goes through MediaStore.Downloads; older
     * versions write the file directly.
     */
    private fun saveRecord(json: String, name: String): Map<String, Any?> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val col = MediaStore.Downloads.EXTERNAL_CONTENT_URI
            // Replace the previous export instead of piling up copies.
            try {
                ctx.contentResolver.delete(
                    col, MediaStore.MediaColumns.DISPLAY_NAME + " = ?", arrayOf(name)
                )
            } catch (_: Throwable) {
            }
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/json")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = try {
                ctx.contentResolver.insert(col, values)
            } catch (t: Throwable) {
                null
            } ?: return mapOf("path" to null, "error" to "insert_failed")
            try {
                ctx.contentResolver.openOutputStream(uri)?.use { it.write(json.toByteArray()) }
                ctx.contentResolver.update(
                    uri,
                    ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                    null,
                    null,
                )
                return mapOf("path" to ("Downloads/" + name), "uri" to uri.toString())
            } catch (t: Throwable) {
                try {
                    ctx.contentResolver.delete(uri, null, null)
                } catch (_: Throwable) {
                }
                return mapOf("path" to null, "error" to (t.message ?: "write_failed"))
            }
        }
        return try {
            val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            if (!dir.exists()) dir.mkdirs()
            val f = File(dir, name)
            f.writeText(json)
            MediaScannerConnection.scanFile(
                ctx, arrayOf(f.absolutePath), arrayOf("application/json"), null
            )
            mapOf("path" to f.absolutePath, "uri" to null)
        } catch (t: Throwable) {
            mapOf("path" to null, "error" to (t.message ?: "write_failed"))
        }
    }

    private fun readRecord(name: String): Map<String, Any?> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val col = MediaStore.Downloads.EXTERNAL_CONTENT_URI
            try {
                ctx.contentResolver.query(
                    col,
                    arrayOf(MediaStore.MediaColumns._ID),
                    MediaStore.MediaColumns.DISPLAY_NAME + " = ?",
                    arrayOf(name),
                    null,
                )?.use { c ->
                    if (c.moveToFirst()) {
                        val uri = ContentUris.withAppendedId(col, c.getLong(0))
                        val text = ctx.contentResolver.openInputStream(uri)
                            ?.use { it.readBytes().toString(Charsets.UTF_8) }
                        if (text != null) return mapOf("json" to text)
                    }
                }
            } catch (t: Throwable) {
                return mapOf("json" to null, "error" to (t.message ?: "read_failed"))
            }
            return mapOf("json" to null, "error" to "not_found")
        }
        return try {
            val f = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                name,
            )
            if (f.exists()) mapOf("json" to f.readText())
            else mapOf("json" to null, "error" to "not_found")
        } catch (t: Throwable) {
            mapOf("json" to null, "error" to (t.message ?: "read_failed"))
        }
    }

    /** SHA-256 of the bytes, computed here so large files are not shipped to Dart. */
    private fun sha256(path: String): Map<String, Any?> {
        return try {
            val md = java.security.MessageDigest.getInstance("SHA-256")
            FileInputStream(File(path)).use { input ->
                val buf = ByteArray(BUF)
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    md.update(buf, 0, n)
                }
            }
            mapOf("sha256" to md.digest().joinToString("") { "%02x".format(it) })
        } catch (t: Throwable) {
            mapOf("sha256" to null, "error" to (t.message ?: "hash_failed"))
        }
    }

    private fun networkType(): String {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val net = cm.activeNetwork ?: return "none"
        val caps = cm.getNetworkCapabilities(net) ?: return "none"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            else -> "other"
        }
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "telegram_backup:upload").apply {
            setReferenceCounted(false)
            acquire(12 * 60 * 60 * 1000L)
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (t: Throwable) {
        }
        wakeLock = null
    }

    // ---------------------------------------------------------------- device

    private fun deviceInfo(): Map<String, Any?> = mapOf(
        "sdk" to Build.VERSION.SDK_INT,
        "release" to Build.VERSION.RELEASE,
        "manufacturer" to Build.MANUFACTURER,
        "model" to Build.MODEL,
        "abis" to Build.SUPPORTED_ABIS.toList(),
        "package" to ctx.packageName
    )

    // ----------------------------------------------------------------- media

    private fun mediaUri(kind: String) = when (kind) {
        "videos" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        else -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    }

    private fun listMedia(kind: String): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val uri = mediaUri(kind)
        val cols = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DATA,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED
        )
        ctx.contentResolver.query(uri, cols, null, null, "${MediaStore.MediaColumns.DATE_MODIFIED} DESC")
            ?.use { c ->
                val iId = c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                val iData = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATA)
                val iName = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                val iSize = c.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
                val iMod = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_MODIFIED)
                while (c.moveToNext()) {
                    val path = c.getString(iData) ?: continue
                    val size = c.getLong(iSize)
                    if (size <= 0L) continue
                    out.add(
                        mapOf(
                            "id" to c.getLong(iId),
                            "path" to path,
                            "name" to (c.getString(iName) ?: File(path).name),
                            "size" to size,
                            "mtime" to c.getLong(iMod) * 1000L,
                            "kind" to kind
                        )
                    )
                }
            }
        return out
    }

    private fun counts(): Map<String, Any?> {
        val media = HashMap<String, Any?>()
        for (kind in listOf("images", "videos", "audio")) {
            var n = 0L
            var bytes = 0L
            val cols = arrayOf(MediaStore.MediaColumns.SIZE)
            ctx.contentResolver.query(mediaUri(kind), cols, null, null, null)?.use { c ->
                val iSize = c.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
                while (c.moveToNext()) {
                    val size = c.getLong(iSize)
                    if (size > 0L) {
                        n += 1
                        bytes += size
                    }
                }
            }
            media[kind] = mapOf("count" to n, "bytes" to bytes)
        }
        val apps = listApps()
        var appBytes = 0L
        for (a in apps) appBytes += (a["size"] as? Long) ?: 0L
        media["apps"] = mapOf("count" to apps.size.toLong(), "bytes" to appBytes)
        return media
    }

    // ------------------------------------------------------------------ apps

    private fun appFiles(ai: ApplicationInfo): List<File> {
        val files = ArrayList<File>()
        ai.sourceDir?.let { files.add(File(it)) }
        ai.splitSourceDirs?.forEach { if (it != null) files.add(File(it)) }
        return files
    }

    private fun listApps(): List<Map<String, Any?>> {
        val pm = ctx.packageManager
        val out = ArrayList<Map<String, Any?>>()
        val infos = pm.getInstalledApplications(PackageManager.GET_META_DATA)
        for (ai in infos) {
            if (ai.packageName == ctx.packageName) continue
            val files = appFiles(ai)
            if (files.isEmpty()) continue
            var size = 0L
            for (f in files) size += try { f.length() } catch (t: Throwable) { 0L }
            var versionName = ""
            var versionCode = 0L
            try {
                val pi = pm.getPackageInfo(ai.packageName, 0)
                versionName = pi.versionName ?: ""
                versionCode = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else pi.versionCode.toLong()
            } catch (t: Throwable) {
                // ignore: an app can vanish between the two calls
            }
            val label = try { pm.getApplicationLabel(ai).toString() } catch (t: Throwable) { ai.packageName }
            val isSystem = (ai.flags and ApplicationInfo.FLAG_SYSTEM) != 0
            out.add(
                mapOf(
                    "package" to ai.packageName,
                    "label" to label,
                    "versionName" to versionName,
                    "versionCode" to versionCode,
                    "apkPath" to (ai.sourceDir ?: ""),
                    "splitCount" to (files.size - 1),
                    "size" to size,
                    "isSystem" to isSystem,
                    "readable" to canRead(files.first())
                )
            )
        }
        out.sortBy { (it["label"] as? String)?.lowercase() ?: "" }
        return out
    }

    /** Can this app actually open another app's APK on this device? */
    private fun canRead(f: File): Boolean = try {
        FileInputStream(f).use { it.read() }
        true
    } catch (t: Throwable) {
        false
    }

    /**
     * The question this whole app depends on: on this Android version, may a
     * normal app open other apps' APK files? Tested on real installed apps.
     */
    private fun probeApkRead(): Map<String, Any?> {
        val pm = ctx.packageManager
        val infos = pm.getInstalledApplications(0)
        var tested = 0
        var ok = 0
        var firstError = ""
        for (ai in infos) {
            if (ai.packageName == ctx.packageName) continue
            val f = File(ai.sourceDir ?: continue)
            tested += 1
            try {
                FileInputStream(f).use { it.read() }
                ok += 1
            } catch (t: Throwable) {
                if (firstError.isEmpty()) firstError = "${t.javaClass.simpleName}: ${t.message}"
            }
        }
        return mapOf(
            "tested" to tested,
            "readable" to ok,
            "works" to (tested > 0 && ok == tested),
            "firstError" to firstError
        )
    }

    /**
     * Copies one media item out of MediaStore into the app's own cache and
     * returns that real file path. TDLib must never be handed a content://
     * URI: it opens plain paths, and a path it cannot open stalls the upload.
     */
    private fun exportMedia(kind: String, id: Long): Map<String, Any?> {
        if (id <= 0L) return mapOf("error" to "no_id")
        val uri = ContentUris.withAppendedId(mediaUri(kind), id)
        var name = "media-$id"
        try {
            ctx.contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
                null, null, null
            )?.use { c ->
                if (c.moveToFirst()) name = c.getString(0) ?: name
            }
        } catch (t: Throwable) {
        }
        val safe = name.replace(Regex("[^A-Za-z0-9._-]"), "_").takeLast(90)
        val dir = File(ctx.cacheDir, "media-export").apply { mkdirs() }
        val out = File(dir, "$id-$safe")
        try {
            val ins = ctx.contentResolver.openInputStream(uri)
                ?: return mapOf("error" to "cannot_open", "message" to "openInputStream returned null")
            ins.use { input ->
                out.outputStream().buffered().use { os ->
                    val buf = ByteArray(BUF)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        os.write(buf, 0, n)
                    }
                }
            }
        } catch (t: Throwable) {
            out.delete()
            return mapOf(
                "error" to "read_failed",
                "message" to "${t.javaClass.simpleName}: ${t.message}"
            )
        }
        if (out.length() <= 0L) {
            out.delete()
            return mapOf("error" to "empty")
        }
        return mapOf("path" to out.absolutePath, "size" to out.length())
    }

    /**
     * Packs an app's base APK and all its split APKs into one .apks zip, so a
     * single Telegram message carries a restorable copy.
     */
    private fun exportApk(pkg: String): Map<String, Any?> {
        if (pkg.isEmpty()) return mapOf("error" to "no_package")
        val pm = ctx.packageManager
        val ai = try {
            pm.getApplicationInfo(pkg, 0)
        } catch (t: Throwable) {
            return mapOf("error" to "not_installed")
        }
        val files = appFiles(ai).filter { it.exists() }
        if (files.isEmpty()) return mapOf("error" to "no_apk")
        var versionCode = 0L
        try {
            val pi = pm.getPackageInfo(pkg, 0)
            versionCode = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else pi.versionCode.toLong()
        } catch (t: Throwable) {
        }
        val dir = File(ctx.cacheDir, "apk-export").apply { mkdirs() }
        val out = File(dir, "$pkg-$versionCode.apks")
        try {
            ZipOutputStream(out.outputStream().buffered()).use { zos ->
                val buf = ByteArray(BUF)
                for (f in files) {
                    zos.putNextEntry(ZipEntry(f.name))
                    FileInputStream(f).use { ins ->
                        while (true) {
                            val n = ins.read(buf)
                            if (n <= 0) break
                            zos.write(buf, 0, n)
                        }
                    }
                    zos.closeEntry()
                }
            }
        } catch (t: Throwable) {
            out.delete()
            return mapOf(
                "error" to "unreadable",
                "message" to "${t.javaClass.simpleName}: ${t.message}"
            )
        }
        return mapOf(
            "path" to out.absolutePath,
            "size" to out.length(),
            "parts" to files.size,
            "versionCode" to versionCode
        )
    }
}
