package moe.zako.viewer

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PLATFORM_STORAGE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                METHOD_GET_APP_STORAGE_DIR -> {
                    result.success(applicationContext.filesDir.absolutePath)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PlatformCapabilitiesHandler.CHANNEL_NAME,
        ).setMethodCallHandler(PlatformCapabilitiesHandler(applicationContext))
    }

    private companion object {
        const val PLATFORM_STORAGE_CHANNEL = "moe.zako.viewer/platform_storage"
        const val METHOD_GET_APP_STORAGE_DIR = "getAppStorageDir"
    }
}
