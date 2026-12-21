package moe.zako.viewer

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var downloadKeepAliveChannel: MethodChannel? = null
    private var pendingNavigateRoute: String? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureNavigateRoute(intent, notifyIfReady = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureNavigateRoute(intent, notifyIfReady = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        captureNavigateRoute(intent, notifyIfReady = false)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PLATFORM_STORAGE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                METHOD_GET_APP_STORAGE_DIR -> {
                    result.success(applicationContext.filesDir.absolutePath)
                }
                METHOD_GET_EXTERNAL_APP_FILES_DIR -> {
                    val extDir = applicationContext.getExternalFilesDir(null)?.absolutePath
                        ?: applicationContext.filesDir.absolutePath
                    result.success(extDir)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PlatformCapabilitiesHandler.CHANNEL_NAME,
        ).setMethodCallHandler(PlatformCapabilitiesHandler(this))

        val keepAliveChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DOWNLOAD_KEEP_ALIVE_CHANNEL,
        )
        downloadKeepAliveChannel = keepAliveChannel
        keepAliveChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                METHOD_REQUEST_NOTIFICATION_PERMISSION -> {
                    handleRequestNotificationPermission(result)
                }
                METHOD_START_OR_UPDATE_DOWNLOAD_NOTIFICATION -> {
                    val title = call.argument<String>("title").orEmpty()
                    val subtitle = call.argument<String>("subtitle").orEmpty()
                    val progress = call.argument<Int>("progress") ?: 0
                    val max = call.argument<Int>("max") ?: 100
                    val indeterminate = call.argument<Boolean>("indeterminate") ?: true
                    val ok = DownloadForegroundService.startOrUpdate(
                        context = applicationContext,
                        title = title,
                        subtitle = subtitle,
                        progress = progress,
                        max = max,
                        indeterminate = indeterminate,
                    )
                    result.success(ok)
                }
                METHOD_STOP_DOWNLOAD_NOTIFICATION -> {
                    DownloadForegroundService.stop(applicationContext)
                    result.success(true)
                }
                METHOD_CONSUME_INITIAL_ROUTE -> {
                    val route = pendingNavigateRoute
                    pendingNavigateRoute = null
                    result.success(route)
                }
                else -> result.notImplemented()
            }
        }

        DownloadForegroundService.onTimeoutCallback = { fgsType ->
            downloadKeepAliveChannel?.invokeMethod(
                EVENT_ON_SERVICE_TIMEOUT,
                mapOf("fgsType" to fgsType),
            )
        }
        DownloadForegroundService.onDiagnosticCallback = { level, message ->
            runOnUiThread {
                downloadKeepAliveChannel?.invokeMethod(
                    EVENT_ON_NATIVE_DIAGNOSTIC,
                    mapOf("level" to level, "message" to message),
                )
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == REQ_POST_NOTIFICATIONS) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                DownloadForegroundService.emitDiagnostic(
                    "WARN",
                    "POST_NOTIFICATIONS permission denied by user",
                )
            }
            val pending = pendingPermissionResult
            pendingPermissionResult = null
            pending?.success(granted)
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        DownloadForegroundService.onTimeoutCallback = null
        DownloadForegroundService.onDiagnosticCallback = null
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        downloadKeepAliveChannel?.setMethodCallHandler(null)
        downloadKeepAliveChannel = null
        super.onDestroy()
    }

    private fun handleRequestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQ_POST_NOTIFICATIONS,
            )
        } catch (_: Throwable) {
            pendingPermissionResult = null
            result.success(false)
        }
    }

    private fun captureNavigateRoute(intent: Intent?, notifyIfReady: Boolean) {
        val route = intent?.getStringExtra(DownloadForegroundService.EXTRA_NAVIGATE_ROUTE)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return
        if (notifyIfReady) {
            val channel = downloadKeepAliveChannel
            if (channel != null) {
                channel.invokeMethod(EVENT_ON_NAVIGATE_ROUTE, route)
                intent.removeExtra(DownloadForegroundService.EXTRA_NAVIGATE_ROUTE)
                return
            }
        }
        pendingNavigateRoute = route
    }

    private companion object {
        const val PLATFORM_STORAGE_CHANNEL = "moe.zako.viewer/platform_storage"
        const val METHOD_GET_APP_STORAGE_DIR = "getAppStorageDir"
        const val METHOD_GET_EXTERNAL_APP_FILES_DIR = "getExternalAppFilesDir"

        const val DOWNLOAD_KEEP_ALIVE_CHANNEL = "moe.zako.viewer/download_keep_alive"
        const val METHOD_REQUEST_NOTIFICATION_PERMISSION = "requestNotificationPermissionIfNeeded"
        const val METHOD_START_OR_UPDATE_DOWNLOAD_NOTIFICATION = "startOrUpdate"
        const val METHOD_STOP_DOWNLOAD_NOTIFICATION = "stop"
        const val METHOD_CONSUME_INITIAL_ROUTE = "consumeInitialRoute"
        const val EVENT_ON_NAVIGATE_ROUTE = "onNavigateRoute"
        const val EVENT_ON_SERVICE_TIMEOUT = "onServiceTimeout"
        const val EVENT_ON_NATIVE_DIAGNOSTIC = "onNativeDiagnostic"
        const val REQ_POST_NOTIFICATIONS = 30103
    }
}
