package io.github.rcat3.dronelab.hivesight

/**
 * The order things happen in when the picture changes, apart from Android so it can be tested:
 * [Pictures] gives it the real ramp, swap and scheduler.
 */
internal object PictureFlow {
    /** The wait for a video's surface at the start of a recording: [TRIES] tries, [EVERY_MS] apart. */
    const val TRIES = 80
    const val EVERY_MS = 50L

    /**
     * Changes the picture. A cut swaps and shows at once. A fade goes out through black, swaps, and
     * comes in only when [swap] says the new picture is ready (a video has its first frame): until
     * then the old picture's last frame mustn't be what comes back.
     */
    fun take(
        cut: Boolean,
        secs: Double,
        mix: () -> Float,
        setMix: (Float) -> Unit,
        ramp: (from: Float, to: Float, secs: Double, done: () -> Unit) -> Unit,
        swap: (ready: () -> Unit) -> Unit,
    ) {
        if (cut) {
            swap {}
            setMix(1f)
        } else {
            ramp(mix(), 0f, secs / 2) { swap { ramp(0f, 1f, secs / 2) {} } }
        }
    }

    /**
     * A dissolve: [prepare] loads the new picture beside the old one, which stays on, and says when it has its first
     * picture; then [ramp] mixes it in from 0 to 1 over [secs], and [finish] makes it the current one. Nothing goes
     * through black.
     */
    fun dissolve(
        secs: Double,
        prepare: (ready: () -> Unit) -> Unit,
        ramp: (from: Float, to: Float, secs: Double, done: () -> Unit) -> Unit,
        finish: () -> Unit,
    ) {
        prepare { ramp(0f, 1f, secs) { finish() } }
    }

    /**
     * Calls [found] with what [get] gives, at once or once it gives one, trying again through
     * [later] up to [TRIES] times; [gaveUp] if it never does.
     */
    fun <T : Any> await(get: () -> T?, later: (() -> Unit) -> Unit, found: (T) -> Unit, gaveUp: () -> Unit, tried: Int = 0) {
        val v = get()
        when {
            v != null -> found(v)
            tried >= TRIES -> gaveUp()
            else -> later { await(get, later, found, gaveUp, tried + 1) }
        }
    }
}
