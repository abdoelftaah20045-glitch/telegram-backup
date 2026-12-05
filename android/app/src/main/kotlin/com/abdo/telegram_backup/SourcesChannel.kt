package com.abdo.telegram_backup

import android.content.ContentUris
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.Executors
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Reads what is on the phone for the Dart side: media from MediaStore and
 * installed apps through PackageManager. No root anywhere.
 */
class SourcesChannel(private val ctx: Context) : MethodChannel.MethodCallHandler {

    companion object {
        const val NAME = "tb/sources"
        private const val BUF = 256 * 1024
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
        else -> throw IllegalArgumentException("unknown method " + call.method)
    }

    // --------------------------------------------------------- run plumbing

    /**
     * "wifi" also covers ethernet; "mobile" is what the Wi-Fi-only switch
     * refuses to upload on.
     */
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

    companion object {
        private var wakeLock: PowerManager.WakeLock? = null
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
