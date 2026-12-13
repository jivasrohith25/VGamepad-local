package com.vcontroller.vcontroller

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.ConnectivityManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.Surface
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import kotlin.math.atan2
import kotlin.math.sqrt

/**
 * Native bridge used instead of third-party plugins:
 *  - "vcontroller/native" : vibration, keep-screen-on, device info, broadcast addresses
 *  - "vcontroller/tilt"   : steering/pitch angles from the fused orientation sensor
 */
class MainActivity : FlutterActivity(), SensorEventListener {
    private var sensorManager: SensorManager? = null
    private var tiltSink: EventChannel.EventSink? = null
    private var activeSensor: Sensor? = null
    private var sensorKind = "none"
    private var multicastLock: WifiManager.MulticastLock? = null
    private val rotationMatrix = FloatArray(9)
    private var lastEmitNs = 0L
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, "vcontroller/native").setMethodCallHandler { call, result ->
            when (call.method) {
                "vibrate" -> {
                    vibrate(
                        (call.argument<Int>("ms") ?: 20).toLong(),
                        call.argument<Int>("amplitude") ?: -1,
                    )
                    result.success(null)
                }
                "cancelVibration" -> {
                    vibrator()?.cancel()
                    result.success(null)
                }
                "keepAwake" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "deviceInfo" -> result.success(
                    mapOf(
                        "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                        "filesDir" to filesDir.absolutePath,
                        "sensor" to bestSensorKind(),
                        "hasAmplitude" to (vibrator()?.hasAmplitudeControl() ?: false),
                    )
                )
                "broadcastAddresses" -> result.success(broadcastAddresses())
                "multicastLock" -> {
                    setMulticastLock(call.argument<Boolean>("on") ?: false)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, "vcontroller/tilt").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                tiltSink = events
                startSensor()
            }

            override fun onCancel(arguments: Any?) {
                stopSensor()
                tiltSink = null
            }
        })
    }

    private fun bestSensorKind(): String {
        val sm = sensorManager ?: return "none"
        return when {
            sm.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR) != null -> "gyro"
            sm.getDefaultSensor(Sensor.TYPE_GRAVITY) != null -> "gravity"
            sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) != null -> "accelerometer"
            else -> "none"
        }
    }

    private fun startSensor() {
        val sm = sensorManager ?: return
        stopSensor()
        // Game rotation vector = gyroscope + accelerometer fusion without the
        // magnetometer: fast, smooth and immune to magnetic interference.
        val candidates = listOf(
            Sensor.TYPE_GAME_ROTATION_VECTOR to "gyro",
            Sensor.TYPE_GRAVITY to "gravity",
            Sensor.TYPE_ACCELEROMETER to "accelerometer",
        )
        for ((type, kind) in candidates) {
            val s = sm.getDefaultSensor(type) ?: continue
            if (sm.registerListener(this, s, 5000)) { // ~200 Hz
                activeSensor = s
                sensorKind = kind
                return
            }
        }
        tiltSink?.error("no_sensor", "No orientation sensor available", null)
    }

    private fun stopSensor() {
        sensorManager?.unregisterListener(this)
        activeSensor = null
    }

    @Suppress("DEPRECATION")
    private fun displayRotation(): Int {
        val r = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display?.rotation
        else windowManager.defaultDisplay.rotation
        return r ?: Surface.ROTATION_0
    }

    override fun onSensorChanged(event: SensorEvent) {
        val sink = tiltSink ?: return
        // Throttle the platform channel to ~125 Hz.
        if (event.timestamp - lastEmitNs < 8_000_000L) return
        lastEmitNs = event.timestamp

        // "Up" direction expressed in device coordinates.
        val gx: Float
        val gy: Float
        val gz: Float
        if (event.sensor.type == Sensor.TYPE_GAME_ROTATION_VECTOR) {
            SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
            gx = rotationMatrix[6]; gy = rotationMatrix[7]; gz = rotationMatrix[8]
        } else {
            gx = event.values[0]; gy = event.values[1]; gz = event.values[2]
        }

        // Re-express in screen coordinates so landscape-left/right both work.
        val sx: Float
        val sy: Float
        when (displayRotation()) {
            Surface.ROTATION_90 -> { sx = -gy; sy = gx }
            Surface.ROTATION_180 -> { sx = -gx; sy = -gy }
            Surface.ROTATION_270 -> { sx = gy; sy = -gx }
            else -> { sx = gx; sy = gy }
        }

        // Steering: rotation about the screen normal, like turning a wheel.
        // Right turn is positive.
        val steer = Math.toDegrees(atan2(-sx.toDouble(), sy.toDouble()))
        // Pitch: 0 when the screen faces you upright, +90 when lying face up.
        val pitch = Math.toDegrees(atan2(gz.toDouble(), sqrt((sx * sx + sy * sy).toDouble())))
        sink.success(doubleArrayOf(steer, pitch, if (sensorKind == "gyro") 1.0 else 0.0))
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    private fun vibrate(ms: Long, amplitude: Int) {
        val v = vibrator() ?: return
        if (!v.hasVibrator() || ms <= 0) return
        mainHandler.post {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val amp = if (amplitude in 1..255 && v.hasAmplitudeControl()) amplitude else VibrationEffect.DEFAULT_AMPLITUDE
                v.vibrate(VibrationEffect.createOneShot(ms, amp))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(ms)
            }
        }
    }

    private fun broadcastAddresses(): List<String> {
        val out = mutableListOf<String>()
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val network = cm.activeNetwork ?: return out
            val props = cm.getLinkProperties(network) ?: return out
            for (la in props.linkAddresses) {
                val addr = la.address as? Inet4Address ?: continue
                val prefix = la.prefixLength
                if (prefix <= 0 || prefix > 30) continue
                val ip = addr.address.fold(0) { acc, b -> (acc shl 8) or (b.toInt() and 0xFF) }
                val mask = -1 shl (32 - prefix)
                val bc = (ip and mask) or mask.inv()
                out.add("${(bc ushr 24) and 0xFF}.${(bc ushr 16) and 0xFF}.${(bc ushr 8) and 0xFF}.${bc and 0xFF}")
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun setMulticastLock(on: Boolean) {
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            if (on) {
                if (multicastLock == null) multicastLock = wifi.createMulticastLock("vcontroller-discovery").apply {
                    setReferenceCounted(false)
                }
                multicastLock?.acquire()
            } else {
                multicastLock?.release()
            }
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        stopSensor()
        setMulticastLock(false)
        super.onDestroy()
    }
}
