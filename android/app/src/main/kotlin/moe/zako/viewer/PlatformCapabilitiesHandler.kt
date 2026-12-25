package moe.zako.viewer

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.WebSettings
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.Executors

class PlatformCapabilitiesHandler(
    private val activity: Activity,
) : MethodChannel.MethodCallHandler {

    private val context: Context = activity.applicationContext
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            METHOD_GET_VIDEO_PLAYERS -> result.success(queryVideoPlayers())
            METHOD_OPEN_EXTERNAL_PLAYER -> handleOpenExternalPlayer(call, result)
            METHOD_EXPORT_PUBLIC_FILE -> handleExportPublicFile(call, result)
            METHOD_SHARE_EXPORTED_FILE -> handleShareExportedFile(call, result)
            METHOD_SET_KEEP_SCREEN_ON -> handleSetKeepScreenOn(call, result)
            METHOD_APPLY_LAUNCHER_ICON -> handleApplyLauncherIcon(call, result)
            METHOD_HAS_STORAGE_PERMISSION -> result.success(hasStoragePermission())
            METHOD_OPEN_MANAGE_STORAGE -> result.success(openManageStorageSettings())
            METHOD_GET_WEBVIEW_CLEARANCE -> handleGetWebViewClearance(call, result)
            METHOD_CLEAR_WEBVIEW_COOKIES -> handleClearWebViewCookies(call, result)
            METHOD_OPEN_EXTERNAL_URL -> handleOpenExternalUrl(call, result)
            METHOD_GET_SYSTEM_HTTP_PROXY -> result.success(querySystemHttpProxy())
            METHOD_SYNC_WEBVIEW_PROXY -> handleSyncWebViewProxy(call, result)
            else -> result.notImplemented()
        }
    }

    private fun queryVideoPlayers(): List<Map<String, String>> {
        val pm = context.packageManager
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(Uri.parse("https://example.com/video.mp4"), "video/*")
        }
        val resolveInfos = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(
                intent,
                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
        }

        val players = mutableListOf<Map<String, String>>()
        val seenPackages = HashSet<String>()
        for (info in resolveInfos) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (pkg == context.packageName || !seenPackages.add(pkg)) continue
            val label = info.loadLabel(pm).toString().trim()
            if (label.isNotEmpty()) {
                players.add(mapOf("name" to label, "id" to pkg))
            }
        }
        return players
    }

    private fun handleOpenExternalPlayer(call: MethodCall, result: MethodChannel.Result) {
        val rawUrl = call.argument<String>("url")?.trim().orEmpty()
        if (rawUrl.isEmpty()) {
            result.success(false)
            return
        }
        val packageName = call.argument<String>("packageName")?.trim()?.takeIf { it.isNotEmpty() }
        val title = call.argument<String>("title")?.trim()?.takeIf { it.isNotEmpty() }
        val headers = call.argument<Map<String, String>>("headers").orEmpty()

        try {
            val isRemoteOrContent =
                rawUrl.startsWith("http://", ignoreCase = true) ||
                    rawUrl.startsWith("https://", ignoreCase = true) ||
                    rawUrl.startsWith("content://", ignoreCase = true)
            val targetUri = if (isRemoteOrContent) {
                Uri.parse(rawUrl)
            } else {
                val localFile = File(rawUrl)
                if (!localFile.exists()) {
                    result.success(false)
                    return
                }
                FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    localFile,
                )
            }

            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(targetUri, "video/*")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (!isRemoteOrContent) {
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                if (packageName != null) {
                    setPackage(packageName)
                }
                if (title != null) {
                    putExtra("title", title)
                }
                if (headers.isNotEmpty()) {
                    val flat = ArrayList<String>(headers.size * 2)
                    headers.forEach { (k, v) ->
                        flat.add(k)
                        flat.add(v)
                    }
                    putExtra("headers", flat.toTypedArray())
                    headers["User-Agent"]?.let { putExtra("User-Agent", it) }
                    headers["Referer"]?.let { putExtra("Referer", it) }
                }
            }

            val launchIntent = if (packageName == null) {
                Intent.createChooser(intent, title ?: "选择外部播放器").apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            } else {
                intent
            }
            context.startActivity(launchIntent)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    private fun handleExportPublicFile(call: MethodCall, result: MethodChannel.Result) {
        val fileName = call.argument<String>("fileName")?.trim().orEmpty()
        val sourcePath = call.argument<String>("sourcePath")?.trim()
        val bytes = call.argument<ByteArray>("bytes")
        val subDir = call.argument<String>("subDir")?.trim()?.takeIf { it.isNotEmpty() } ?: "ZakoViewer"
        val mimeType = call.argument<String>("mimeType")?.trim()?.takeIf { it.isNotEmpty() }
            ?: "application/octet-stream"

        if (fileName.isEmpty() || (bytes == null && sourcePath.isNullOrEmpty())) {
            result.success(null)
            return
        }

        ioExecutor.execute {
            val exported = exportFileStreaming(fileName, sourcePath, bytes, subDir, mimeType)
            mainHandler.post { result.success(exported) }
        }
    }

    private fun exportFileStreaming(
        fileName: String,
        sourcePath: String?,
        bytes: ByteArray?,
        subDir: String,
        mimeType: String,
    ): Map<String, String>? {
        val rawSubDir = subDir.trim().trim('/').ifEmpty { "ZakoViewer" }
        val cleanSubDir = if (rawSubDir == "ZakoViewer" || rawSubDir.startsWith("ZakoViewer/")) {
            rawSubDir
        } else {
            "ZakoViewer/$rawSubDir"
        }
        val publicDownloadsRoot =
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)?.absolutePath
                ?: "/storage/emulated/0/Download"
        val displayPath = "$publicDownloadsRoot/$cleanSubDir/$fileName"
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = context.contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, mimeType)
                    put(
                        MediaStore.Downloads.RELATIVE_PATH,
                        "${Environment.DIRECTORY_DOWNLOADS}/$cleanSubDir",
                    )
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: return null
                try {
                    resolver.openOutputStream(uri)?.use { out ->
                        if (bytes != null) {
                            out.write(bytes)
                        } else if (!sourcePath.isNullOrEmpty()) {
                            FileInputStream(File(sourcePath)).use { input ->
                                input.copyTo(out, 65536)
                            }
                        }
                        out.flush()
                    } ?: throw IllegalStateException("Cannot open MediaStore stream")
                    val finishValues = ContentValues().apply {
                        put(MediaStore.Downloads.IS_PENDING, 0)
                    }
                    resolver.update(uri, finishValues, null, null)
                    mapOf(
                        "displayPath" to displayPath,
                        "shareUri" to uri.toString(),
                        "fileName" to fileName,
                    )
                } catch (_: Throwable) {
                    try { resolver.delete(uri, null, null) } catch (_: Throwable) {}
                    null
                }
            } else {
                @Suppress("DEPRECATION")
                val downloadsDir = Environment.getExternalStoragePublicDirectory(
                    Environment.DIRECTORY_DOWNLOADS,
                )
                val targetDir = File(downloadsDir, cleanSubDir)
                if (!targetDir.exists()) targetDir.mkdirs()
                val destFile = File(targetDir, fileName)
                FileOutputStream(destFile).use { out ->
                    if (bytes != null) {
                        out.write(bytes)
                    } else if (!sourcePath.isNullOrEmpty()) {
                        FileInputStream(File(sourcePath)).use { input ->
                            input.copyTo(out, 65536)
                        }
                    }
                    out.flush()
                }
                val uri = FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    destFile,
                )
                mapOf(
                    "displayPath" to destFile.absolutePath,
                    "shareUri" to uri.toString(),
                    "fileName" to fileName,
                )
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun handleShareExportedFile(call: MethodCall, result: MethodChannel.Result) {
        val target = call.argument<String>("shareTarget")?.trim().orEmpty()
        val mimeType = call.argument<String>("mimeType")?.trim()?.takeIf { it.isNotEmpty() }
            ?: "*/*"
        val title = call.argument<String>("title")?.trim()?.takeIf { it.isNotEmpty() }
            ?: "分享文件"
        if (target.isEmpty()) {
            result.success(false)
            return
        }
        try {
            val uri = if (target.startsWith("content://", ignoreCase = true)) {
                Uri.parse(target)
            } else {
                val file = File(target)
                if (!file.exists()) {
                    result.success(false)
                    return
                }
                FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    file,
                )
            }
            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(shareIntent, title).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(chooser)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    private fun handleSetKeepScreenOn(call: MethodCall, result: MethodChannel.Result) {
        val enabled = call.argument<Boolean>("enabled") ?: false
        mainHandler.post {
            try {
                if (enabled) {
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(true)
            } catch (_: Throwable) {
                result.success(false)
            }
        }
    }

    private fun handleApplyLauncherIcon(call: MethodCall, result: MethodChannel.Result) {
        val preset = call.argument<String>("preset")?.trim()?.lowercase() ?: "default"
        val targetAlias = PRESET_ALIAS_MAP[preset] ?: DEFAULT_ALIAS
        val pm = context.packageManager

        fun isAliasEnabled(aliasName: String): Boolean {
            val comp = ComponentName(context, "${context.packageName}$aliasName")
            return when (pm.getComponentEnabledSetting(comp)) {
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED -> false
                else -> aliasName == DEFAULT_ALIAS
            }
        }

        try {
            val currentActiveAlias =
                PRESET_ALIAS_MAP.values.firstOrNull { isAliasEnabled(it) } ?: DEFAULT_ALIAS
            if (currentActiveAlias == targetAlias) {
                result.success(null)
                return
            }

            // 1. Enable target alias first so the launcher always retains an active entry.
            pm.setComponentEnabledSetting(
                ComponentName(context, "${context.packageName}$targetAlias"),
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )

            // 2. Disable all other aliases.
            for (aliasName in PRESET_ALIAS_MAP.values) {
                if (aliasName == targetAlias) continue
                pm.setComponentEnabledSetting(
                    ComponentName(context, "${context.packageName}$aliasName"),
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP,
                )
            }
            result.success(null)
        } catch (e: Throwable) {
            result.error("ICON_SYNC_FAILED", e.message, null)
        }
    }

    private fun hasStoragePermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.WRITE_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun openManageStorageSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        return try {
            val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                data = Uri.parse("package:${context.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        } catch (_: Throwable) {
            try {
                val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(fallback)
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    private fun handleGetWebViewClearance(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")?.trim().orEmpty()
        if (url.isEmpty()) {
            result.success(mapOf("cookie" to "", "userAgent" to ""))
            return
        }
        mainHandler.post {
            try {
                val cookieManager = CookieManager.getInstance()
                cookieManager.flush()
                val cookie = cookieManager.getCookie(url).orEmpty()
                val userAgent = WebSettings.getDefaultUserAgent(context).orEmpty()
                result.success(
                    mapOf(
                        "cookie" to cookie,
                        "userAgent" to userAgent,
                    ),
                )
            } catch (_: Throwable) {
                result.success(mapOf("cookie" to "", "userAgent" to ""))
            }
        }
    }

    /**
     * Expires every cookie visible at each requested domain (host-only and
     * Domain-scoped variants, path `/`). Callers exclude domains shared with
     * other installed plugins, so no other source is logged out. Cookies
     * scoped to a parent domain or a non-root path cannot be enumerated via
     * [CookieManager] and are left untouched rather than clearing all.
     */
    private fun handleClearWebViewCookies(call: MethodCall, result: MethodChannel.Result) {
        val domains = call.argument<List<String>>("domains").orEmpty()
            .map { it.trim().lowercase().removePrefix("*.").removePrefix(".") }
            .filter { it.isNotEmpty() }
            .distinct()
        if (domains.isEmpty()) {
            result.success(true)
            return
        }
        mainHandler.post {
            try {
                val cookieManager = CookieManager.getInstance()
                for (domain in domains) {
                    val url = "https://$domain/"
                    val names = cookieManager.getCookie(url).orEmpty()
                        .split(';')
                        .map { it.substringBefore('=').trim() }
                        .filter { it.isNotEmpty() }
                        .distinct()
                    for (name in names) {
                        val expired = "$name=; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Max-Age=0; Path=/"
                        cookieManager.setCookie(url, expired)
                        cookieManager.setCookie(url, "$expired; Domain=$domain")
                    }
                }
                cookieManager.flush()
                result.success(true)
            } catch (_: Throwable) {
                result.success(false)
            }
        }
    }

    private fun handleOpenExternalUrl(call: MethodCall, result: MethodChannel.Result) {
        val rawUrl = call.argument<String>("url")?.trim().orEmpty()
        if (!rawUrl.startsWith("http://", ignoreCase = true) &&
            !rawUrl.startsWith("https://", ignoreCase = true)
        ) {
            result.success(false)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    private fun querySystemHttpProxy(): String {
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val proxyInfo = cm?.defaultProxy
            val host = proxyInfo?.host?.trim().orEmpty()
            val port = proxyInfo?.port ?: 0
            if (host.isNotEmpty() && port in 1..65535) {
                val formatted = if (host.contains(":") && !host.startsWith("[")) "[$host]" else host
                return "$formatted:$port"
            }
        } catch (_: Throwable) {
            // Fall through to JVM system properties below.
        }
        val sysHost = System.getProperty("http.proxyHost")?.trim().orEmpty()
        val sysPort = System.getProperty("http.proxyPort")?.trim()?.toIntOrNull() ?: 0
        if (sysHost.isNotEmpty() && sysPort in 1..65535) {
            val formatted = if (sysHost.contains(":") && !sysHost.startsWith("[")) "[$sysHost]" else sysHost
            return "$formatted:$sysPort"
        }
        return ""
    }

    private fun handleSyncWebViewProxy(call: MethodCall, result: MethodChannel.Result) {
        val mode = call.argument<String>("mode")?.trim()?.lowercase() ?: "direct"
        val proxyUrl = call.argument<String>("proxyUrl")?.trim().orEmpty()
        mainHandler.post {
            try {
                if (!WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) {
                    result.success(mapOf("supported" to false, "applied" to false))
                    return@post
                }
                val controller = ProxyController.getInstance()
                val executor = java.util.concurrent.Executor { runnable -> mainHandler.post(runnable) }
                when (mode) {
                    "system" -> {
                        controller.clearProxyOverride(executor) {
                            result.success(mapOf("supported" to true, "applied" to true))
                        }
                    }
                    "custom" -> {
                        if (proxyUrl.isEmpty()) {
                            result.success(mapOf("supported" to true, "applied" to false))
                            return@post
                        }
                        val config = ProxyConfig.Builder()
                            .addProxyRule(proxyUrl)
                            .addBypassRule("127.0.0.1")
                            .addBypassRule("localhost")
                            .addBypassRule("<local>")
                            .build()
                        controller.setProxyOverride(config, executor) {
                            result.success(mapOf("supported" to true, "applied" to true))
                        }
                    }
                    else -> {
                        val config = ProxyConfig.Builder()
                            .addDirect()
                            .build()
                        controller.setProxyOverride(config, executor) {
                            result.success(mapOf("supported" to true, "applied" to true))
                        }
                    }
                }
            } catch (_: Throwable) {
                result.success(mapOf("supported" to false, "applied" to false))
            }
        }
    }

    companion object {
        const val CHANNEL_NAME = "moe.zako.viewer/platform_capabilities"
        private const val METHOD_GET_VIDEO_PLAYERS = "getVideoPlayers"
        private const val METHOD_OPEN_EXTERNAL_PLAYER = "openExternalPlayer"
        private const val METHOD_EXPORT_PUBLIC_FILE = "exportPublicFile"
        private const val METHOD_SHARE_EXPORTED_FILE = "shareExportedFile"
        private const val METHOD_SET_KEEP_SCREEN_ON = "setKeepScreenOn"
        private const val METHOD_APPLY_LAUNCHER_ICON = "applyLauncherIcon"
        private const val METHOD_HAS_STORAGE_PERMISSION = "hasStoragePermission"
        private const val METHOD_OPEN_MANAGE_STORAGE = "openManageStorageSettings"
        private const val METHOD_GET_WEBVIEW_CLEARANCE = "getWebViewClearance"
        private const val METHOD_CLEAR_WEBVIEW_COOKIES = "clearWebViewCookies"
        private const val METHOD_OPEN_EXTERNAL_URL = "openExternalUrl"
        private const val METHOD_GET_SYSTEM_HTTP_PROXY = "getSystemHttpProxy"
        private const val METHOD_SYNC_WEBVIEW_PROXY = "syncWebViewProxy"

        private const val DEFAULT_ALIAS = ".MainActivityAliasDefault"

        private val PRESET_ALIAS_MAP = mapOf(
            "default" to DEFAULT_ALIAS,
            "monet" to ".MainActivityAliasMonet",
            "pink" to ".MainActivityAliasPink",
            "blue" to ".MainActivityAliasBlue",
            "green" to ".MainActivityAliasGreen",
            "yellow" to ".MainActivityAliasYellow",
            "purple" to ".MainActivityAliasPurple",
            "red" to ".MainActivityAliasRed",
            "teal" to ".MainActivityAliasTeal",
        )
    }
}
