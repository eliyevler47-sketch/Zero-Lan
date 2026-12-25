import glob
import os
import re

MANIFEST = 'android/app/src/main/AndroidManifest.xml'

PERMS = [
    'INTERNET', 'ACCESS_NETWORK_STATE', 'ACCESS_WIFI_STATE',
    'CHANGE_WIFI_MULTICAST_STATE', 'WAKE_LOCK', 'FOREGROUND_SERVICE',
    'FOREGROUND_SERVICE_DATA_SYNC', 'POST_NOTIFICATIONS',
    'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS', 'MANAGE_EXTERNAL_STORAGE',
]

MAIN_ACTIVITY = """package __PKG__

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.StatFs
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "zerolan/native")
            .setMethodCallHandler { call, result ->
                val i = Intent(this, TransferService::class.java)
                try {
                    when (call.method) {
                        "start" -> {
                            if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                            result.success(null)
                        }
                        "stop" -> {
                            stopService(i)
                            result.success(null)
                        }
                        "keepScreen" -> {
                            val on = call.argument<Boolean>("on") ?: false
                            runOnUiThread {
                                if (on) {
                                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                                } else {
                                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                                }
                            }
                            result.success(null)
                        }
                        "freeSpace" -> {
                            val path = call.argument<String>("path") ?: "/storage/emulated/0"
                            var target = File(path)
                            while (!target.exists() && target.parentFile != null) {
                                target = target.parentFile!!
                            }
                            val stat = StatFs(target.absolutePath)
                            result.success(mapOf(
                                "free" to stat.availableBytes,
                                "total" to stat.totalBytes
                            ))
                        }
                        "sysinfo" -> {
                            val map = mutableMapOf<String, Any>()
                            try {
                                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                                @Suppress("DEPRECATION")
                                val info = wm.connectionInfo
                                if (info != null) {
                                    map["linkMbps"] = info.linkSpeed
                                    map["rssi"] = info.rssi
                                    map["freqMHz"] = info.frequency
                                    if (Build.VERSION.SDK_INT >= 29) {
                                        map["rxMbps"] = info.rxLinkSpeedMbps
                                    }
                                }
                            } catch (_: Exception) {}

                            try {
                                val bm = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                                val temp = bm?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, -1) ?: -1
                                if (temp > 0) {
                                    map["battTempC"] = temp / 10.0
                                }
                            } catch (_: Exception) {}

                            try {
                                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                                map["screenOn"] = pm.isInteractive
                                map["powerSave"] = pm.isPowerSaveMode
                                if (Build.VERSION.SDK_INT >= 29) {
                                    map["thermal"] = pm.currentThermalStatus
                                }
                            } catch (_: Exception) {}

                            result.success(map)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("svc", e.message, null)
                }
            }
    }
}
"""

SERVICE = """package __PKG__

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

class TransferService : Service() {
    private var wifiLock: WifiManager.WifiLock? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel("zerolan", "Zero-Lan", NotificationManager.IMPORTANCE_LOW)
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "zerolan")
        else Notification.Builder(this)
        val n = builder
            .setContentTitle("Zero-Lan")
            .setContentText("Transfer servisi aktif")
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(1, n)
        }

        val wm = applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
        if (wifiLock == null) {
            val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            else @Suppress("DEPRECATION") WifiManager.WIFI_MODE_FULL_HIGH_PERF
            wifiLock = wm.createWifiLock(mode, "zerolan:wifi").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        if (multicastLock == null) {
            multicastLock = wm.createMulticastLock("zerolan:mc").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        if (wakeLock == null) {
            val pm = getSystemService(POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "zerolan:cpu").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        try { wifiLock?.release() } catch (_: Exception) {}
        try { multicastLock?.release() } catch (_: Exception) {}
        try { wakeLock?.release() } catch (_: Exception) {}
        super.onDestroy()
    }
}
"""

GRADLE_KTS_FIX = """// zerolan-compilesdk
subprojects {
    val zlFix = Action<Project> {
        if (name != "app") {
            extensions.findByName("android")?.withGroovyBuilder { "compileSdkVersion"(36) }
        }
    }
    if (state.executed) zlFix.execute(this) else afterEvaluate(zlFix)
}

"""

GRADLE_GROOVY_FIX = """// zerolan-compilesdk
subprojects {
    def zlFix = { p ->
        if (p.name != 'app' && p.hasProperty('android')) {
            p.android.compileSdkVersion 36
        }
    }
    if (project.state.executed) {
        zlFix(project)
    } else {
        afterEvaluate(zlFix)
    }
}

"""


def patch_gradle():
    for path, fix in (('android/build.gradle.kts', GRADLE_KTS_FIX),
                      ('android/build.gradle', GRADLE_GROOVY_FIX)):
        if not os.path.exists(path):
            continue
        with open(path, encoding='utf-8') as f:
            g = f.read()
        if 'zerolan-compilesdk' in g:
            return
        if 'allprojects' in g:
            g = g.replace('allprojects', fix + 'allprojects', 1)
        else:
            g = g + '\n' + fix
        with open(path, 'w', encoding='utf-8') as f:
            f.write(g)
        print('Gradle compileSdk yamasi uygulandi:', path)
        return
    raise SystemExit('android/build.gradle(.kts) bulunamadi')


with open(MANIFEST, encoding='utf-8') as f:
    m = f.read()

if 'TransferService' not in m:
    m = m.replace(
        '<application',
        '<application android:usesCleartextTraffic="true" '
        'android:requestLegacyExternalStorage="true"', 1)
    perms = ''.join(
        '<uses-permission android:name="android.permission.%s"/>\n    ' % p
        for p in PERMS)
    m = m.replace('<application', perms + '<application', 1)
    m = re.sub(r'android:label="[^"]*"', 'android:label="Zero-Lan"', m, count=1)
    m = m.replace(
        '</application>',
        '    <service android:name=".TransferService" android:exported="false" '
        'android:foregroundServiceType="dataSync"/>\n    </application>', 1)
