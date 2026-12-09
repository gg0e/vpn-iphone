package com.gg0e.vpn_iphone

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vpn_bridge").setMethodCallHandler { call, result ->
            when (call.method) {
                "connect" -> {
                    val config = call.argument<String>("config")
                    if (config == null) result.error("args", "missing config", null) else connect(config, result)
                }
                "disconnect" -> {
                    BoxVpnService.requestStop(this)
                    result.success(null)
                }
                "status" -> result.success(BoxVpnService.status)
                "lastError" -> result.success(BoxVpnService.lastError)
                "logs" -> result.success(BoxVpnService.logs())
                else -> result.notImplemented()
            }
        }
    }

    private fun connect(config: String, result: MethodChannel.Result) {
        File(filesDir, "config.json").writeText(config)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
        }
        val intent = VpnService.prepare(this)
        if (intent != null) {
            pendingResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(intent, 1)
        } else {
            startVpn()
            result.success(null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 1) return
        val r = pendingResult
        pendingResult = null
        if (resultCode == RESULT_OK) {
            startVpn()
            r?.success(null)
        } else {
            r?.error("denied", "ما سمحت للتطبيق يسوي VPN", null)
        }
    }

    private fun startVpn() {
        BoxVpnService.status = "connecting"
        val i = Intent(this, BoxVpnService::class.java)
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
    }
}
