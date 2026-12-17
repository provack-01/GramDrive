package app.gramdrive.gramdrive

import android.app.PictureInPictureParams
import android.os.Build
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Lets the video player shrink into a small floating window.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.gramdrive/pip")
            .setMethodCallHandler { call, result ->
                if (call.method == "enter" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    try {
                        enterPictureInPictureMode(
                            PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(16, 9))
                                .build()
                        )
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("pip", e.message, null)
                    }
                } else {
                    result.error("pip", "Not supported", null)
                }
            }
    }
}
