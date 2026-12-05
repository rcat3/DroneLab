package io.github.rcat3.dronelab.hivesight

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Surface
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

/**
 * Where the phone is pointing, for a 360 picture (layout "eq"). Uses the game rotation vector (gyro and
 * accelerometer, no compass, so it does not jump near metal) and turns it into a row-major 3x3 matrix that
 * takes a direction in the screen's frame (x right, y up, z toward the eyes) to the world (x east-ish,
 * y north-ish, z up), with the heading at the last [recenter] taken as north.
 */
class HeadTracker(private val context: Context, private val rotation: () -> Int) : SensorEventListener {
    private val sm = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val sensor: Sensor? = sm.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
    private val raw = FloatArray(9)
    private val remapped = FloatArray(9)
    @Volatile private var out = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)
    private var yaw0 = 0f
    @Volatile private var wantCenter = true
    val available get() = sensor != null

    private var on = false

    /** Listens to the sensor only while a 360 picture needs it (a new run starts straight ahead). */
    @Synchronized fun want(listen: Boolean) {
        if (listen == on) return
        on = listen
        if (listen) {
            wantCenter = true
            sensor?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_FASTEST) }
        } else sm.unregisterListener(this)
    }

    /** Take where the phone points now as straight ahead (the next reading sets it). */
    fun recenter() { wantCenter = true }

    /** The latest matrix, row-major. */
    fun matrix(): FloatArray = out

    override fun onAccuracyChanged(s: Sensor?, a: Int) {}

    override fun onSensorChanged(e: SensorEvent) {
        SensorManager.getRotationMatrixFromVector(raw, e.values)
        // The matrix is relative to the phone's natural orientation: re-express it for how the screen is turned
        val (ax, ay) = when (rotation()) {
            Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
            Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
            Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
            else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
        }
        SensorManager.remapCoordinateSystem(raw, ax, ay, remapped)
        val m = remapped
        // The way the eyes look is -z of the screen: its heading is the yaw
        if (wantCenter) { yaw0 = atan2(-m[2], -m[5]); wantCenter = false }
        val c = cos(yaw0); val s = sin(yaw0)
        // Rotate the world by -heading about the up axis (rows 0 and 1)
        out = floatArrayOf(
            c * m[0] - s * m[3], c * m[1] - s * m[4], c * m[2] - s * m[5],
            s * m[0] + c * m[3], s * m[1] + c * m[4], s * m[2] + c * m[5],
            m[6], m[7], m[8],
        )
    }
}
