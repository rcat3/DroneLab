package io.github.rcat3.dronelab.hivesight

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Surface
import kotlin.math.asin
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

    private var firstNs = 0L

    /** The sensor has been giving readings for long enough to have settled since it started: [facing] and [matrix] mean something. */
    @Volatile var ready = false; private set

    /**
     * Starts listening when a 360 picture first needs the sensor, and then keeps listening (through flat pictures and
     * black, so that where the viewer faces, and what a carried-over picture keeps, still mean something) until [stop].
     */
    @Synchronized fun want() {
        if (on) return
        on = true
        wantCenter = true
        firstNs = 0L
        sensor?.let { sm.registerListener(this, it, PowerOptions.now.headPeriodUs) }
    }

    /** Stops listening and forgets the last picture's aim: the next run starts again from straight ahead. */
    @Synchronized fun stop() {
        if (on) sm.unregisterListener(this)
        on = false
        ready = false
        hasPrevYaw = false; hasPrevPitch = false
    }

    /** Take where the phone points now as straight ahead (the next reading sets it). */
    fun recenter() { wantCenter = true; recenters++ }

    /** Counts [recenter]s, so the renderer can turn the picture showing to face its action again. */
    @Volatile var recenters = 0; private set

    /** Which way the phone faces now: yaw (clockwise from straight ahead, radians) and pitch (up positive). */
    fun facing(): Pair<Float, Float> {
        val m = out
        val x = -m[2]; val y = -m[5]; val z = -m[8]
        return atan2(x, y) to asin(z.coerceIn(-1f, 1f))
    }

    // What the last 360 picture was aimed with, for the next one to carry over: the turn it was given and its heading (radians)
    private var prevYaw = 0f; private var prevPitch = 0f
    private var prevHeadYaw = 0f; private var prevHeadPitch = 0f
    private var hasPrevYaw = false; private var hasPrevPitch = false

    /**
     * Works out how a 360 picture is turned when it first shows, from its heading (where its action is: yaw to the right,
     * pitch up, radians). Without carry the action is straight ahead of the viewer. With it the viewer keeps how far they were
     * from the last picture's action, so the picture is only moved by how the two headings differ. Pitch is
     * carried by default, so looking up or down is never taken as the new straight ahead. Returns the turn
     * (yaw, pitch) to put on the picture, which the picture keeps while it shows.
     */
    fun aim(headYaw: Float, headPitch: Float, carryYaw: Boolean, carryPitch: Boolean): Pair<Float, Float> {
        val (psi, theta) = facing()
        val yaw = if (carryYaw && hasPrevYaw) prevYaw + (headYaw - prevHeadYaw) else headYaw - psi
        // With no earlier picture, a level head is looking at the action
        val pitch = if (carryPitch) (if (hasPrevPitch) prevPitch + (headPitch - prevHeadPitch) else headPitch) else headPitch - theta
        prevYaw = yaw; prevHeadYaw = headYaw; hasPrevYaw = true
        prevPitch = pitch; prevHeadPitch = headPitch; hasPrevPitch = true
        return yaw to pitch
    }

    /** The showing picture was turned by [dy], [dp] as its action moved: what a later picture carries over moves with it. */
    fun nudge(dy: Float, dp: Float) { prevYaw += dy; prevHeadYaw += dy; prevPitch += dp; prevHeadPitch += dp }

    /** The viewer double tapped (so they face straight ahead): a picture's action is there, on the yaw axis, again. */
    fun reaimYaw(headYaw: Float): Float { prevYaw = headYaw; prevHeadYaw = headYaw; hasPrevYaw = true; return headYaw }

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
        // The first readings after the sensor starts can be well off: straight ahead keeps being taken until they've settled
        if (firstNs == 0L) firstNs = e.timestamp
        val settled = e.timestamp - firstNs >= SETTLE_NS
        if (wantCenter) { yaw0 = atan2(-m[2], -m[5]); if (settled) wantCenter = false }
        val c = cos(yaw0); val s = sin(yaw0)
        // Rotate the world by -heading about the up axis (rows 0 and 1)
        out = floatArrayOf(
            c * m[0] - s * m[3], c * m[1] - s * m[4], c * m[2] - s * m[5],
            s * m[0] + c * m[3], s * m[1] + c * m[4], s * m[2] + c * m[5],
            m[6], m[7], m[8],
        )
        ready = settled
    }

    private companion object { const val SETTLE_NS = 300_000_000L }
}
