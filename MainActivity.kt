package com.volkov.volkov_vpn

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private companion object {
        const val REQUEST_VPN = 7001
        const val REQUEST_NOTIFICATIONS = 7002
    }

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var pendingStart: MethodChannel.Result? = null

    private val bridgeListener: (Map<String, Any?>) -> Unit = { event ->
        main.post { sink?.success(event) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, "volkov/vpn").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    VpnBridge.pendingConfig = call.argument<String>("config")
                    VpnBridge.pendingName = call.argument<String>("name") ?: ""
                    VpnBridge.pendingProbeHost = call.argument<String>("probeHost") ?: ""
                    VpnBridge.pendingProbePort = call.argument<Int>("probePort") ?: 0
                    VpnBridge.pendingProbeSni = call.argument<String>("probeSni") ?: ""
                    requestStart(result)
                }
                "stop" -> {
                    VolkovVpnService.instance?.stopVpn()
                    result.success(null)
                }
                "saveText" -> {
                    val key = call.argument<String>("key")
                    if (key == null) {
                        result.error("bad_args", "key is null", null)
                    } else {
                        getSharedPreferences("volkov", MODE_PRIVATE).edit()
                            .putString(key, call.argument<String>("value") ?: "")
                            .apply()
                        result.success(null)
                    }
                }
                "loadText" -> {
                    val key = call.argument<String>("key")
                    val value = if (key == null) {
                        null
                    } else {
                        getSharedPreferences("volkov", MODE_PRIVATE).getString(key, null)
                    }
                    result.success(value)
                }
                "readLog" -> {
                    val file = LibboxSetup.logFile(this)
                    val text = runCatching {
                        if (file.exists()) file.readLines().takeLast(120).joinToString("\n") else ""
                    }.getOrDefault("")
                    result.success(text)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, "volkov/vpn/events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sink = events
                    VpnBridge.addListener(bridgeListener)
                    events.success(mapOf("status" to VpnBridge.status))
                }

                override fun onCancel(arguments: Any?) {
                    VpnBridge.removeListener(bridgeListener)
                    sink = null
                }
            },
        )
    }

    private fun requestStart(result: MethodChannel.Result) {
        if (VpnBridge.status == "connecting" || VpnBridge.status == "connected") {
            result.success(null)
            return
        }
        askNotificationPermission()
        val consent = VpnService.prepare(this)
        if (consent == null) {
            launchService(result)
        } else {
            pendingStart?.error("cancelled", "Запрос разрешения заменён новым", null)
            pendingStart = result
            @Suppress("DEPRECATION")
            startActivityForResult(consent, REQUEST_VPN)
        }
    }

    private fun launchService(result: MethodChannel.Result?) {
        val intent = Intent(this, VolkovVpnService::class.java).setAction(VolkovVpnService.ACTION_START)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
        result?.success(null)
    }

    private fun askNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_VPN) {
            val result = pendingStart
            pendingStart = null
            if (resultCode == RESULT_OK) {
                launchService(result)
            } else {
                result?.error("vpn_denied", "Разрешение на VPN не выдано", null)
            }
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }
}
