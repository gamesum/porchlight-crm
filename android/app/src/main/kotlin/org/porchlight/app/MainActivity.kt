package org.porchlight.app

import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Bridges two things the Dart side needs to call the Places REST API with the
 * SAME Android-restricted key the map already uses:
 *
 *  - mapsApiKey: the key injected into the manifest from local.properties, so
 *    no key is ever written into Dart source.
 *  - signingSha1: this build's signing certificate. Google's web services
 *    accept X-Android-Package + X-Android-Cert to satisfy an "Android apps"
 *    key restriction. Reading it at runtime means debug and release builds
 *    both work without hardcoding a fingerprint that would go stale.
 */
class MainActivity : FlutterActivity() {
    private val channel = "org.porchlight.app/config"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "mapsApiKey" -> result.success(readMapsKey())
                    "signingSha1" -> result.success(readSigningSha1())
                    "packageName" -> result.success(packageName)
                    else -> result.notImplemented()
                }
            }
    }

    private fun readMapsKey(): String? = try {
        val ai = packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
        ai.metaData?.getString("com.google.android.geo.API_KEY")
    } catch (e: PackageManager.NameNotFoundException) {
        null
    }

    @Suppress("DEPRECATION")
    private fun readSigningSha1(): String? = try {
        val sigs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val info = packageManager.getPackageInfo(
                packageName, PackageManager.GET_SIGNING_CERTIFICATES
            )
            info.signingInfo?.apkContentsSigners
        } else {
            packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures
        }
        sigs?.firstOrNull()?.let { sig ->
            MessageDigest.getInstance("SHA1")
                .digest(sig.toByteArray())
                .joinToString("") { "%02X".format(it) }
        }
    } catch (e: Exception) {
        null
    }
}
