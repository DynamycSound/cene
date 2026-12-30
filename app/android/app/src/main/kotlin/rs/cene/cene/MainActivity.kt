package rs.cene.cene

import android.net.ConnectivityManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // na mobilnom internetu se nova baza ne preuzima sama
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rs.cene/net").setMethodCallHandler { call, result ->
            if (call.method == "metered") {
                result.success(getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered)
            } else {
                result.notImplemented()
            }
        }
    }
}
