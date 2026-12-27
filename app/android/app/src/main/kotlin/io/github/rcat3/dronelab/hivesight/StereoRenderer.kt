package io.github.rcat3.dronelab.hivesight

import android.graphics.SurfaceTexture
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLSurfaceView
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

/**
 * Draws the decoded video into two eye viewports with Cardboard-style barrel
 * pre-distortion. Images are head-locked (the camera is fixed; head tracking
 * would only make the illusion worse).
 *
 * Geometry is physical: lens positions come from mm and the screen's dpi, and
 * distortion radius is measured in tan-angle units (screen distance / 39 mm
 * eye-relief), so k1/k2 match published Cardboard viewer profiles
 * (Cardboard v2: k1 = 0.34, k2 = 0.55).
 */
class StereoRenderer(
    private val pxPerMm: Float,
    /** No picture at all (a recording played on its own): black, with the spiral, words and light pulse drawn on it. */
    private val blank: Boolean = false,
    /** Current (glided) binaural beat frequency from the audio engine, for photic sync. */
    private val beatHz: () -> Float,
    private val onSurfaceReady: (Surface) -> Unit,
    private val requestRender: () -> Unit,
    /** Head orientation for 360 pictures (layout "eq"); null: they look straight ahead. */
    private val head: HeadTracker? = null,
) : GLSurfaceView.Renderer {

    private var program = 0
    @Volatile var videoW = 0
    @Volatile var videoH = 0
    @Volatile var renderedFrames = 0L; private set
    private var width = 1
    private var height = 1
    private var fade = 0f
    private var lastNs = 0L
    // Animation phases are accumulated here (not computed from absolute time) so
    // changing a speed never makes the pattern jump, and floats never lose precision.
    private var spin = 0.0
    private var lastRecenters = 0
    // A live session's 360 view: the picture on air as last seen, when to aim the next one, and the Guide's last "bring it round"
    private var liveSource: String? = null
    private var reaimAtNs = 0L
    private var lastReaim: Int? = null
    private var zoomPhase = 0.0
    private var photicPhase = 0.0
    private var photicRamp = 0f
    private var hueDrift = 0.0
    /** Guide preview capture; null when not wired up. */
    @Volatile var preview: PreviewVideo? = null
    private var fbo = 0
    private var fboTex = 0
    private var fboW = 0
    private var fboH = 0
    val words = Words()

    /** Choices put to the viewer (see [AskMenu]). [onMenuPick] is told when one is picked, on the render thread. */
    val menu = AskMenu(head = { head }, onPick = { onMenuPick?.invoke() })
    @Volatile var onMenuPick: (() -> Unit)? = null

    // What a recording's picture is (blank mode): 0 black, 1 the video decoded to the surface,
    // 2 a still, 3 a colour. [pictureMix] fades it (a transition) under the spiral, words and pulse.
    @Volatile var pictureMix = 1f
    /**
     * Two pictures can be held at once (a dissolve): [cur] is the one on show, the other is the one coming in.
     * Each has its own mode (0 black, 1 video decoded to its surface, 2 a still, 3 a colour), size, layout and
     * textures. [dissolveT] is how much of the other shows (0 none, 1 all of it); [promote] makes it the current one.
     */
    val slots = arrayOf(PictureSlot(), PictureSlot())
    @Volatile var cur = 0; private set
    @Volatile var dissolveT = 0f
    private val slotLock = Any()
    fun promote() = synchronized(slotLock) { cur = 1 - cur; dissolveT = 0f }
    fun surfaceOf(i: Int): Surface? = slots[i].surface

    /**
     * Gives picture [i] a new surface for the next video (it is null until the next frame makes it). A hardware decoder
     * that has been released can keep its hold on the surface it had for a second or more, and a new decoder can't
     * connect to a surface that is still held, so each video gets a surface of its own.
     */
    fun renewSurface(i: Int) {
        slots[i].surface = null
        slots[i].renewWanted = true
        requestRender()
    }
    /** The exit gesture: black at once, whatever the Guide says. */
    @Volatile var exiting = false
    private lateinit var quad: FloatBuffer
    private val u = HashMap<String, Int>()

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        program = buildProgram(VERT, FRAG)
        for (name in UNIFORMS) u[name] = GLES20.glGetUniformLocation(program, name)
        quad = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
            .apply { put(floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)); position(0) }

        val t = IntArray(1)
        for ((i, sl) in slots.withIndex()) {
            GLES20.glGenTextures(1, t, 0)
            sl.oesTex = t[0]
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0 + 2 * i)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, sl.oesTex)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)

            // The still's texture (an empty one till there's a picture)
            GLES20.glGenTextures(1, t, 0)
            sl.stillTex = t[0]
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1 + 2 * i)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, sl.stillTex)
            GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, 1, 1, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)

        words.onSurfaceCreated(::buildProgram)
        menu.onSurfaceCreated(::buildProgram)
        fbo = 0; fboTex = 0; fboW = 0; fboH = 0 // new EGL context: old objects are gone

        for (sl in slots) {
            sl.texture?.release()
            val st = SurfaceTexture(sl.oesTex)
            st.setOnFrameAvailableListener { sl.frameAvailable = true; requestRender() }
            sl.texture = st
            android.opengl.Matrix.setIdentityM(sl.texMatrix, 0)
            sl.surface = Surface(st)
        }
        onSurfaceReady(slots[0].surface!!)
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) {
        width = w; height = h
    }

    /**
     * Whether nothing on the screen is moving (a recording's black, still or colour with no effects, words or choice
     * up): worked out from the last frame, for the power saving experiment that draws less often then.
     */
    private fun still(): Boolean {
        if (!blank || exiting || lastEq || !fadeSettled || photicRamp > 0f || Params.b("photic.on")) return false
        if (Params.f("spiral.amount") > 0f) return false
        val s = slots[cur]
        if (s.mode == 1 || s.frameAvailable || synchronized(slotLock) { dissolveT } > 0.001f) return false
        val sig = Params.signature()
        val same = sig == lastSig && pictureMix == lastMix
        lastSig = sig; lastMix = pictureMix
        return same && words.idle && menu.idle
    }
    private var lastSig = 0
    private var lastMix = 1f
    private var lastEq = false
    private var fadeSettled = false

    override fun onDrawFrame(gl: GL10?) {
        if (slots[0].texture == null) return
        // About 10 draws a second while nothing moves: asleep, the draw loop keeps the screen and the GPU idle
        if (PowerOptions.now.slowWhenStill && still()) {
            try { Thread.sleep(STILL_FRAME_MS) } catch (_: InterruptedException) {}
        }
        for (sl in slots) {
            if (sl.renewWanted) {
                sl.renewWanted = false
                sl.frameAvailable = false
                sl.texture?.release()
                val fresh = SurfaceTexture(sl.oesTex)
                fresh.setOnFrameAvailableListener { sl.frameAvailable = true; requestRender() }
                sl.texture = fresh
                sl.surface = Surface(fresh)
            }
            val st = sl.texture ?: continue
            if (sl.frameAvailable) {
                sl.frameAvailable = false
                st.updateTexImage()
                st.getTransformMatrix(sl.texMatrix)
                renderedFrames++
            }
        }
        val ia: Int
        val mixB: Float
        synchronized(slotLock) { ia = cur; mixB = dissolveT }
        val sa = slots[ia]
        val sb = slots[1 - ia]
        val dissolving = blank && mixB > 0.001f

        // Smooth fade toward the target over fx.fade_s seconds.
        val now = System.nanoTime()
        val dt = if (lastNs == 0L) 0f else (now - lastNs) / 1e9f
        lastNs = now
        val target = if (videoW == 0 && !blank) 0f else Params.f("fx.fade").coerceIn(0f, 1f)
        val rate = 1f / Params.f("fx.fade_s").coerceAtLeast(0.01f)
        if (exiting) { fade = 0f; words.clearNow() }
        else fade = if (fade < target) minOf(target, fade + rate * dt) else maxOf(target, fade - rate * dt)
        fadeSettled = fade == target

        spin = (spin + 2 * Math.PI * Params.f("spiral.speed") * dt) % (2 * Math.PI)
        zoomPhase = (zoomPhase + Params.f("spiral.zoom_hz") * dt) % 1.0
        val photicHz = (if (Params.b("photic.sync")) beatHz() else Params.f("photic.hz"))
            .coerceIn(0f, MAX_PHOTIC_HZ)
        photicPhase = (photicPhase + 2 * Math.PI * photicHz * dt) % (2 * Math.PI)
        // Photic stimulation always ramps in slowly (3 s) and out quickly (0.3 s).
        photicRamp = if (Params.b("photic.on")) minOf(1f, photicRamp + dt / 3f) else maxOf(0f, photicRamp - dt / 0.3f)
        val cycle = Params.f("photic.hue_cycle_s")
        if (cycle > 0.05f) hueDrift = (hueDrift + dt / cycle) % 1.0
        if (!exiting) words.update(dt, spin, zoomPhase, beatHz())
        if (blank) { if (exiting) menu.close(); menu.update(dt) }

        GLES20.glViewport(0, 0, width, height)
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        val noPicture = !blank && (videoW == 0 || videoH == 0)
        if (noPicture && words.idle) return

        GLES20.glUseProgram(program)
        // The current picture's textures on units 0 and 1, the one coming in on 2 and 3
        for ((k, sl) in listOf(sa, sb).withIndex()) {
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0 + 2 * k)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, sl.oesTex)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1 + 2 * k)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, sl.stillTex)
            sl.pendingStill?.let { bmp ->
                sl.pendingStill = null
                android.opengl.GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
                bmp.recycle()
            }
        }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glUniform1i(u["uTex"]!!, 0)
        GLES20.glUniform1i(u["uStill"]!!, 1)
        GLES20.glUniform1i(u["uTexB"]!!, 2)
        GLES20.glUniform1i(u["uStillB"]!!, 3)

        GLES20.glUniformMatrix4fv(u["uTexMat"]!!, 1, false, sa.texMatrix, 0)
        GLES20.glUniformMatrix4fv(u["uTexMatB"]!!, 1, false, sb.texMatrix, 0)
        val pos = GLES20.glGetAttribLocation(program, "aPos")
        GLES20.glEnableVertexAttribArray(pos)
        GLES20.glVertexAttribPointer(pos, 2, GLES20.GL_FLOAT, false, 0, quad)

        // Stereo layout of the incoming frame:
        //   mono  one image for both eyes          sbs  side-by-side, full width per eye
        //   hsbs  side-by-side, squeezed (half)    tb   top-bottom (left eye on top)
        //   htb   top-bottom, squeezed (half)
        val ga = Geo(if (blank) (sa.layout ?: "mono") else Params.s("stream.layout"),
            if (blank) sa.picW else videoW, if (blank) sa.picH else videoH)
        val gb = Geo(sb.layout ?: "mono", sb.picW, sb.picH)
        val leftOnly = Params.b("fx.mono")
        val swap = Params.b("fx.swap")
        val eyeW = width / 2
        val sepPx = Params.f("view.lens_sep_mm") * pxPerMm
        val lensY = height / 2f + Params.f("view.lens_y_mm") * pxPerMm
        val radius = EYE_RELIEF_MM * pxPerMm
        val halfH = 0.7f * Params.f("view.zoom").coerceAtLeast(0.05f)
        val conv = Params.f("view.convergence")
        val vert = Params.f("view.vertical")

        val kNow = floatArrayOf(Params.f("view.k1"), Params.f("view.k2"))
        GLES20.glUniform2f(u["uK"]!!, kNow[0], kNow[1])
        // Each picture: what it is and how it's placed (a still's zoom, fit and place, a colour) the way the
        // Guide's sender does. The one going out keeps what it was frozen with; the other follows the settings.
        fun slotUniforms(sl: PictureSlot, g: Geo, sfx: String, mode: Float) {
            GLES20.glUniform2f(u["uImgHalf$sfx"]!!, halfH * g.aspect, halfH)
            GLES20.glUniform1f(u["uMode$sfx"]!!, mode)
            val look = sl.frozen ?: Look.now()
            val rgb = look.rgb
            GLES20.glUniform3f(u["uColor$sfx"]!!, (rgb shr 16 and 255) / 255f, (rgb shr 8 and 255) / 255f, (rgb and 255) / 255f)
            GLES20.glUniform2f(u["uStillSize$sfx"]!!, sl.stillW.toFloat(), sl.stillH.toFloat())
            GLES20.glUniform4f(u["uStillA$sfx"]!!, look.zoom.coerceIn(0.05f, 40f), look.fit,
                if (g.layout == "hsbs" || g.layout == "htb") 1f else 0f, 0f)
            GLES20.glUniform2f(u["uStillPos$sfx"]!!, look.x.coerceIn(-1f, 1f), look.y.coerceIn(-1f, 1f))
        }
        slotUniforms(sa, ga, "", if (blank) sa.mode.toFloat() else 1f)
        slotUniforms(sb, gb, "B", if (dissolving) sb.mode.toFloat() else 0f)
        val eqA = ga.equirect && (!blank || sa.mode == 1 || sa.mode == 2)
        val eqB = gb.equirect && (sb.mode == 1 || sb.mode == 2) && dissolving
        GLES20.glUniform1f(u["uEq"]!!, if (eqA) (if (ga.half) 2f else 1f) else 0f)
        GLES20.glUniform1f(u["uEqB"]!!, if (eqB) (if (gb.half) 2f else 1f) else 0f)
        // the sensor runs only while a 360 picture shows (including one dissolving in, or the view would jump when it became the
        // current picture and the sensor started), and it starts straight ahead
        lastEq = eqA || eqB
        if (eqA || eqB) head?.want()
        // Live, every picture comes in the one video stream, so a change of picture is only known from what the sender says
        // is on air: the new one's action is put in front of the viewer (unless they keep their place) half way through the
        // change over, where a fade is black. The Guide can also ask for it at any time (live.reaim).
        if (!blank && head != null) {
            val source = Params.s("stream.source")
            if (liveSource != null && source != liveSource && !Params.b("image.carry_yaw")) {
                val half = if (Params.s("switch.effect") == "cut") 0f else Params.f("switch.secs") / 2f
                reaimAtNs = System.nanoTime() + (half * 1e9f).toLong()
            }
            liveSource = source
            if (reaimAtNs != 0L && System.nanoTime() >= reaimAtNs) { reaimAtNs = 0L; sa.aimed = false }
            val asked = Params.i("live.reaim")
            if (lastReaim != null && asked != lastReaim) { sa.aimed = false; sa.carryYaw = false }
            lastReaim = asked
        }
        // Each 360 picture is turned when it first shows so that its action (heading) is where the author meant it
        // (see HeadTracker.aim); a double tap brings the action of the ones showing round in front again
        if (head != null) {
            val rc = head.recenters
            val retap = rc != lastRecenters
            lastRecenters = rc
            for ((on, sl) in listOf(eqA to sa, eqB to sb)) {
                if (!on) continue
                if (!sl.aimed) {
                    // not until the sensor can say where they're facing (it has only just started for the first 360 picture)
                    if (head.available && !head.ready) continue
                    val h = sl.heading
                    val hy = Math.toRadians((h?.get(0) ?: Params.f("image.heading_yaw")).toDouble()).toFloat()
                    val hp = Math.toRadians((h?.get(1) ?: Params.f("image.heading_pitch")).toDouble()).toFloat()
                    val (y, p) = head.aim(hy, hp, sl.carryYaw ?: Params.b("image.carry_yaw"), sl.carryPitch ?: Params.b("image.carry_pitch"))
                    sl.aimYaw = y; sl.aimPitch = p; sl.aimHeadYaw = hy; sl.aimHeadPitch = hp; sl.aimed = true
                    if (!blank) sl.carryYaw = null
                } else {
                    // Live: the Guide's action sliders turn the picture showing, as they move
                    if (!blank && sl.heading == null) {
                        val dy = Math.toRadians(Params.f("image.heading_yaw").toDouble()).toFloat() - sl.aimHeadYaw
                        val dp = Math.toRadians(Params.f("image.heading_pitch").toDouble()).toFloat() - sl.aimHeadPitch
                        if (dy != 0f || dp != 0f) {
                            sl.aimYaw += dy; sl.aimPitch += dp; sl.aimHeadYaw += dy; sl.aimHeadPitch += dp
                            head.nudge(dy, dp)
                        }
                    }
                    if (retap) sl.aimYaw = head.reaimYaw(sl.aimHeadYaw)
                }
            }
        }
        GLES20.glUniform3f(u["uAim"]!!, if (eqA) sa.aimYaw else 0f, if (eqA) sa.aimPitch else 0f, if (eqA) sa.aimHeadYaw else 0f)
        GLES20.glUniform3f(u["uAimB"]!!, if (eqB) sb.aimYaw else 0f, if (eqB) sb.aimPitch else 0f, if (eqB) sb.aimHeadYaw else 0f)
        val hm = head?.matrix() ?: IDENTITY3
        // Row-major in, column-major out (a transpose, which ES 2.0 can't do for us)
        GLES20.glUniformMatrix3fv(u["uHead"]!!, 1, false, floatArrayOf(hm[0], hm[3], hm[6], hm[1], hm[4], hm[7], hm[2], hm[5], hm[8]), 0)
        GLES20.glUniform1f(u["uMixB"]!!, if (dissolving) mixB.coerceIn(0f, 1f) else 0f)
        GLES20.glUniform1f(u["uPic"]!!, if (blank) pictureMix.coerceIn(0f, 1f) else 1f)
        GLES20.glUniform1f(u["uMirror"]!!, if (Params.b("fx.mirror")) 1f else 0f)
        GLES20.glUniform1f(u["uRot"]!!, if (Params.b("fx.rotate180")) 1f else 0f)
        GLES20.glUniform1f(u["uFade"]!!, fade)
        GLES20.glUniform1f(u["uBright"]!!, Params.f("fx.brightness"))
        GLES20.glUniform1f(u["uContrast"]!!, Params.f("fx.contrast"))
        GLES20.glUniform1f(u["uSat"]!!, Params.f("fx.saturation"))
        GLES20.glUniform3f(u["uTint"]!!, Params.f("fx.tint_r"), Params.f("fx.tint_g"), Params.f("fx.tint_b"))
        GLES20.glUniform1f(u["uInvert"]!!, if (Params.b("fx.invert")) 1f else 0f)
        GLES20.glUniform1f(u["uVignette"]!!, Params.f("fx.vignette"))
        GLES20.glUniform1f(u["uGrid"]!!, if (Params.b("view.grid")) 1f else 0f)
        GLES20.glUniform1f(u["uEdge"]!!, (height / 2f) / radius)

        val sp = hsv(Params.f("spiral.hue"), Params.f("spiral.sat"))
        GLES20.glUniform4f(u["uSpiral"]!!, Params.f("spiral.amount").coerceIn(0f, 1f), spin.toFloat(),
            Params.i("spiral.arms").coerceIn(1, 12).toFloat(), Params.f("spiral.twist"))
        GLES20.glUniform2f(u["uSpiral2"]!!, 1.0f - 0.97f * Params.f("spiral.sharp").coerceIn(0f, 1f),
            zoomPhase.toFloat())
        GLES20.glUniform3f(u["uSpiralColor"]!!, sp[0], sp[1], sp[2])
        val pc = hsv(((Params.f("photic.hue") + hueDrift) % 1.0).toFloat(), Params.f("photic.sat"))
        GLES20.glUniform3f(u["uPhoticColor"]!!, pc[0], pc[1], pc[2])
        val pDepth = Params.f("photic.depth").coerceIn(0f, 1f) * photicRamp
        val pAmount = Params.f("photic.amount").coerceIn(0f, 1f) * photicRamp
        val alternate = Params.b("photic.alternate")

        // Draws both eyes into the current framebuffer at `s` x screen resolution.
        // All pixel-space uniforms scale with it, so the image is identical, just smaller.
        fun drawEyes(s: Float) {
          GLES20.glUniform1f(u["uR"]!!, radius * s)
          val ew = Math.round(eyeW * s)
          val eh = Math.round(height * s)
          for (eye in 0..1) { // 0 = left, 1 = right
            val x0 = eye * ew
            GLES20.glViewport(x0, 0, ew, eh)
            GLES20.glUniform2f(u["uOrigin"]!!, x0.toFloat(), 0f)
            // Lens centre in viewport-local px: the lenses sit symmetric about the screen centre.
            val lensX = if (eye == 0) width / 2f - sepPx / 2f else sepPx / 2f
            GLES20.glUniform2f(u["uLens"]!!, lensX * s, lensY * s)
            // Which part of each picture this eye shows
            for ((g, sfx) in listOf(ga to "", gb to "B")) {
                var srcEye = if (swap) 1 - eye else eye
                if (leftOnly || !(g.sideBySide || g.topBottom)) srcEye = 0
                val u0 = if (g.sideBySide) srcEye * 0.5f else 0f
                // Texture v runs bottom-up, so the top half (left eye) starts at 0.5.
                val v0 = if (g.topBottom) (if (srcEye == 0) 0.5f else 0f) else if (g.packed) 1f - g.subH else 0f
                GLES20.glUniform4f(u["uEyeRect$sfx"]!!, u0, g.subW, v0, g.subH)
            }
            val sign = if (eye == 0) 1f else -1f
            GLES20.glUniform2f(u["uShift"]!!, sign * conv, sign * vert * 0.5f)
            // Smooth (sinusoidal) brightness pulse; alternate mode puts the eyes in anti-phase.
            val ph = photicPhase + if (alternate && eye == 1) Math.PI else 0.0
            val pulse = 1f - pDepth * (0.5f - 0.5f * kotlin.math.sin(ph).toFloat())
            GLES20.glUniform2f(u["uPhotic"]!!, pAmount, pulse)
            if (!noPicture) GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            // The words, over it, through the same lens
            words.drawEye(quad, x0.toFloat(), lensX * s, lensY * s, radius * s, kNow[0], kNow[1], sign, fade)
            // The choice put to the viewer, if there is one, over the words
            if (blank) menu.drawEye(quad, x0.toFloat(), lensX * s, lensY * s, radius * s, kNow[0], kNow[1], sign)
            GLES20.glUseProgram(program)
            GLES20.glEnableVertexAttribArray(pos)
            GLES20.glVertexAttribPointer(pos, 2, GLES20.GL_FLOAT, false, 0, quad)
          }
        }

        drawEyes(1f)

        // Guide preview: redraw small into an offscreen buffer, after the real
        // frame, so the Vessel's display is never delayed. Lens distortion is
        // switched off here: the lenses cancel it, so the flat image is closer to
        // what the Vessel actually perceives.
        val pv = preview
        if (pv != null && pv.due(now)) {
            val pw = PREVIEW_WIDTH
            val ph = Math.round(PREVIEW_WIDTH.toFloat() * height / width)
            ensureFbo(pw, ph)
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo)
            GLES20.glViewport(0, 0, pw, ph)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            GLES20.glUniform2f(u["uK"]!!, 0f, 0f)
            kNow[0] = 0f; kNow[1] = 0f
            drawEyes(pw.toFloat() / width)
            val buf = pv.buffer(pw, ph)
            GLES20.glReadPixels(0, 0, pw, ph, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buf)
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
            pv.submit(buf, pw, ph)
        }
        GLES20.glDisableVertexAttribArray(pos)
    }

    private fun ensureFbo(w: Int, h: Int) {
        if (fbo != 0 && fboW == w && fboH == h) return
        if (fbo != 0) {
            GLES20.glDeleteFramebuffers(1, intArrayOf(fbo), 0)
            GLES20.glDeleteTextures(1, intArrayOf(fboTex), 0)
        }
        val t = IntArray(1)
        GLES20.glGenTextures(1, t, 0); fboTex = t[0]
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, fboTex)
        GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, w, h, 0,
            GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glGenFramebuffers(1, t, 0); fbo = t[0]
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo)
        GLES20.glFramebufferTexture2D(GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0,
            GLES20.GL_TEXTURE_2D, fboTex, 0)
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        // Leave the current video texture bound on unit 0 for the draw that follows.
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, slots[cur].oesTex)
        fboW = w; fboH = h
    }

    fun release() {
        for (sl in slots) { sl.texture?.release(); sl.texture = null; sl.surface = null }
    }

    private fun buildProgram(vs: String, fs: String): Int {
        fun compile(type: Int, src: String): Int {
            val s = GLES20.glCreateShader(type)
            GLES20.glShaderSource(s, src)
            GLES20.glCompileShader(s)
            val ok = IntArray(1)
            GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
            check(ok[0] != 0) { "shader compile failed: " + GLES20.glGetShaderInfoLog(s) }
            return s
        }
        val p = GLES20.glCreateProgram()
        GLES20.glAttachShader(p, compile(GLES20.GL_VERTEX_SHADER, vs))
        GLES20.glAttachShader(p, compile(GLES20.GL_FRAGMENT_SHADER, fs))
        GLES20.glLinkProgram(p)
        val ok = IntArray(1)
        GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok, 0)
        check(ok[0] != 0) { "link failed: " + GLES20.glGetProgramInfoLog(p) }
        return p
    }

    companion object {
        /** Lens-to-screen distance used to convert screen mm into tan-angle units. */
        const val EYE_RELIEF_MM = 39f

        private val IDENTITY3 = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)

        private val UNIFORMS = listOf(
            "uTex", "uTexMat", "uOrigin", "uLens", "uR", "uK", "uImgHalf", "uEyeRect", "uShift",
            "uMode", "uColor", "uPic", "uStill", "uStillSize", "uStillA", "uStillPos", "uMirror", "uRot", "uFade", "uBright", "uContrast", "uSat", "uTint", "uInvert",
            "uVignette", "uGrid", "uEdge", "uSpiral", "uSpiral2", "uSpiralColor",
            "uPhotic", "uPhoticColor", "uMixB", "uEq", "uEqB", "uHead", "uAim", "uAimB",
            "uTexB", "uTexMatB", "uImgHalfB", "uEyeRectB", "uModeB", "uColorB", "uStillB", "uStillSizeB", "uStillAB", "uStillPosB",
        )

        /** Flicker ceiling. Above this a 120 Hz display can't render a clean sine anyway. */
        const val MAX_PHOTIC_HZ = 30f

        /** How long a frame takes while nothing moves, with the slow-when-still option. */
        const val STILL_FRAME_MS = 90L
        const val PREVIEW_WIDTH = 640

        fun hsv(h: Float, s: Float, v: Float = 1f): FloatArray {
            val hh = ((h % 1f) + 1f) % 1f * 6f
            val i = hh.toInt()
            val f = hh - i
            val p = v * (1 - s); val q = v * (1 - s * f); val t = v * (1 - s * (1 - f))
            return when (i) {
                0 -> floatArrayOf(v, t, p); 1 -> floatArrayOf(q, v, p); 2 -> floatArrayOf(p, v, t)
                3 -> floatArrayOf(p, q, v); 4 -> floatArrayOf(t, p, v); else -> floatArrayOf(v, p, q)
            }
        }

        private const val VERT = """
            attribute vec2 aPos;
            void main() { gl_Position = vec4(aPos, 0.0, 1.0); }
        """

        /**
         * What one picture looks like at a point: rgb, and alpha 1 where the picture is (inside its frame, and not
         * black). Made twice: for the current picture (no suffix) and the one coming in (suffix B), each with its
         * own textures, layout and placement.
         */
        private const val PIC_FN = """
            uniform samplerExternalOES uTex@@;
            uniform sampler2D uStill@@;
            uniform vec3 uColor@@;
            uniform vec2 uStillSize@@, uStillPos@@;
            uniform vec4 uStillA@@;   // zoom, fit (0 fit, 1 fill, 2 stretch), squeezed layout, -
            uniform mat4 uTexMat@@;
            uniform vec2 uImgHalf@@;  // half extent of the image, tan-angle units
            uniform vec4 uEyeRect@@;  // u0, width, v0, height of this eye in the texture
            uniform float uMode@@;
            uniform vec3 uAim@@;      // this 360 picture's turn (yaw), tilt (pitch) and action heading, radians: puts the action where the author did
            uniform float uEq@@;      // 1: the video is a 360 picture (equirectangular), looked into by where the head points; 2: a 180 one (the front half, black behind)

            vec4 pic@@(vec2 q) {
                if (uEq@@ > 0.5 && uMode@@ > 0.5 && uMode@@ < 2.5) {
                    // q is a tan-angle position in the eye's view: that is a direction, which the head's
                    // orientation takes into the world, where the picture is wrapped round
                    vec2 e = q;
                    if (uRot > 0.5) e = -e;
                    if (uMirror > 0.5) e.x = -e.x;
                    vec3 w = uHead * normalize(vec3(e, -1.0));
                    // turned about the upright, then the sphere tilted about the axis across the action (a true rotation:
                    // sliding the picture up or down would bend it)
                    float lon = atan(w.x, w.y) + uAim@@.x - uAim@@.z;
                    vec3 p = vec3(sin(lon) * length(w.xy), cos(lon) * length(w.xy), w.z);
                    float c = cos(uAim@@.y), s = sin(uAim@@.y);
                    p = vec3(p.x, p.y * c - p.z * s, p.y * s + p.z * c);
                    vec2 eq = vec2(fract((atan(p.x, p.y) + uAim@@.z) / 6.2831853 + 0.5),
                                   asin(clamp(p.z, -1.0, 1.0)) / 3.1415927 + 0.5);
                    // this eye's part of the frame (all of it for a mono picture, a half for a stereo one)
                    float ey = clamp(eq.y, 0.002, 0.998);
                    float edge = 1.0;
                    if (uEq@@ > 1.5) {
                        // a 180 picture covers the quarter turn either side of straight ahead (the frame holds only that);
                        // it fades out over the last few degrees so the edge isn't a hard cut
                        float d = 0.25 - abs(eq.x - 0.5);
                        if (d <= 0.0) return vec4(0.0);
                        edge = smoothstep(0.0, 0.03, d);
                        eq.x = 0.5 + (eq.x - 0.5) * 2.0;
                    }
                    if (uMode@@ > 1.5) {
                        // a still: its rows run top down, the eye's part of it starts at 1 - (v0 + height)
                        vec2 st = vec2(uEyeRect@@.x + eq.x * uEyeRect@@.y,
                                       1.0 - (uEyeRect@@.z + uEyeRect@@.w) + (1.0 - ey) * uEyeRect@@.w);
                        return vec4(texture2D(uStill@@, st).rgb * edge, 1.0);
                    }
                    vec2 tc = vec2(uEyeRect@@.x + eq.x * uEyeRect@@.y, uEyeRect@@.z + ey * uEyeRect@@.w);
                    return vec4(texture2D(uTex@@, (uTexMat@@ * vec4(tc, 0.0, 1.0)).xy).rgb * edge, 1.0);
                }
                vec2 uv = q / (2.0 * uImgHalf@@) + 0.5 + uShift;
                if (uRot > 0.5) uv = 1.0 - uv;
                if (uMirror > 0.5) uv.x = 1.0 - uv.x;
                bool inside = uv.x >= 0.0 && uv.y >= 0.0 && uv.x <= 1.0 && uv.y <= 1.0;
                if (!(inside && uMode@@ > 0.5)) return vec4(0.0);
                vec3 c;
                vec2 tc = vec2(uEyeRect@@.x + uv.x * uEyeRect@@.y, uEyeRect@@.z + uv.y * uEyeRect@@.w);
                if (uMode@@ > 2.5) c = uColor@@;
                else if (uMode@@ > 1.5) {
                    // The part of the picture this eye shows, in pixels, placed in the 1280 x 720 frame
                    vec2 region0 = vec2(uEyeRect@@.x, 1.0 - (uEyeRect@@.z + uEyeRect@@.w));
                    vec2 rpx = uEyeRect@@.yw * uStillSize@@;
                    vec2 eyepx = vec2(1280.0, 720.0);
                    vec2 s = vec2(min(eyepx.x / rpx.x, eyepx.y / rpx.y));
                    if (uStillA@@.y > 1.5 || uStillA@@.z > 0.5) s = eyepx / rpx;
                    else if (uStillA@@.y > 0.5) s = vec2(max(eyepx.x / rpx.x, eyepx.y / rpx.y));
                    s *= uStillA@@.x;
                    vec2 d = rpx * s;
                    vec2 t = (eyepx - d) / 2.0 + uStillPos@@ * abs(d - eyepx) / 2.0;
                    vec2 src = (vec2(uv.x, 1.0 - uv.y) * eyepx - t) / s;
                    if (src.x >= 0.0 && src.y >= 0.0 && src.x <= rpx.x && src.y <= rpx.y)
                        c = texture2D(uStill@@, region0 + src / uStillSize@@).rgb;
                    else c = vec3(0.0);
                }
                else c = texture2D(uTex@@, (uTexMat@@ * vec4(tc, 0.0, 1.0)).xy).rgb;
                return vec4(c, 1.0);
            }
        """

        private val FRAG = """
            #extension GL_OES_EGL_image_external : require
            precision highp float;
            uniform vec2 uOrigin;   // viewport origin (px)
            uniform vec2 uLens;     // lens centre within viewport (px)
            uniform float uR;       // px per tan-angle unit
            uniform vec2 uK;        // radial distortion k1, k2
            uniform vec2 uShift;    // convergence / vertical alignment (image units)
            uniform float uPic, uMirror, uRot, uFade, uBright, uContrast, uSat, uInvert, uVignette, uGrid, uEdge;
            uniform float uMixB;    // how much of the picture coming in shows (a dissolve)
            uniform mat3 uHead;     // screen directions -> world, for 360 pictures
            uniform vec3 uTint;
            uniform vec4 uSpiral;       // amount, spin angle, arms, twist
            uniform vec2 uSpiral2;      // edge softness, zoom phase (0..1)
            uniform vec3 uSpiralColor;
            uniform vec2 uPhotic;       // amount (colour field mix), pulse brightness for this eye
            uniform vec3 uPhoticColor;
        """ + PIC_FN.replace("@@", "") + PIC_FN.replace("@@", "B") + """

            vec3 adjust(vec3 c) {
                c = (c - 0.5) * uContrast + 0.5 + uBright;
                float l = dot(c, vec3(0.299, 0.587, 0.114));
                c = mix(vec3(l), c, uSat) * uTint;
                return mix(c, 1.0 - c, uInvert);
            }

            void main() {
                vec2 p = (gl_FragCoord.xy - uOrigin - uLens) / uR;
                float r2 = dot(p, p);
                vec2 q = p * (1.0 + uK.x * r2 + uK.y * r2 * r2);
                vec2 uv = q / (2.0 * uImgHalf) + 0.5 + uShift;
                if (uRot > 0.5) uv = 1.0 - uv;
                if (uMirror > 0.5) uv.x = 1.0 - uv.x;
                bool inside = uv.x >= 0.0 && uv.y >= 0.0 && uv.x <= 1.0 && uv.y <= 1.0;
                vec3 c = vec3(0.0);
                vec4 a = pic(q);
                if (a.a > 0.5) c = adjust(a.rgb);
                if (uMixB > 0.001) {
                    // A dissolve: the two pictures mixed, each as it looks on its own (nothing dips to black)
                    vec4 b = picB(q);
                    c = mix(c, b.a > 0.5 ? adjust(b.rgb) : vec3(0.0), uMixB);
                }
                c *= uPic;

                // Logarithmic spiral centred on the lens (drawn in undistorted lens space,
                // so it is perfectly round through the optics).
                if (uSpiral.x > 0.001) {
                    float r = max(length(q), 1e-4);
                    float th = atan(q.y, q.x);
                    float v = sin(uSpiral.z * (th - uSpiral.y) + uSpiral.w * log(r) - 6.2831853 * uSpiral2.y);
                    float s = smoothstep(-uSpiral2.x, uSpiral2.x, v);
                    s = mix(0.5, s, smoothstep(0.0, 0.08, r)); // avoid aliasing at the centre
                    c = mix(c, uSpiralColor * s, uSpiral.x);
                }

                // Light-and-sound-machine colour field + brightness pulse.
                c = mix(c, uPhoticColor, uPhotic.x) * uPhotic.y;

                if (inside && uGrid > 0.5) {
                    // Lines every 0.1 in image space: should look straight through the lens
                    // when k1/k2 are right.
                    vec2 g = abs(fract(uv * 10.0 + 0.5) - 0.5);
                    float line = 1.0 - smoothstep(0.0, 0.03, min(g.x, g.y));
                    c = mix(c, vec3(0.2, 1.0, 0.4), line * 0.8);
                }

                float edge = length(p) / uEdge;
                c *= 1.0 - uVignette * smoothstep(0.55, 1.05, edge);
                gl_FragColor = vec4(clamp(c, 0.0, 1.0) * uFade, 1.0);
            }
        """
    }
}

/** Where a picture's still is placed and what colour it is: frozen on the one going out, so it keeps its look. */
class Look(val zoom: Float, val x: Float, val y: Float, val fit: Float, val rgb: Int) {
    companion object {
        /** The settings as they are now. */
        fun now() = Look(Params.f("image.zoom"), Params.f("image.x"), Params.f("image.y"),
            when (Params.s("image.fit")) { "fill" -> 1f; "stretch" -> 2f; else -> 0f }, Params.i("color.rgb"))
    }
}

/** One of the two pictures: its kind, size, layout, a still waiting for the GPU, and its textures and surface. */
class PictureSlot {
    /** 0 black, 1 a video decoded to [surface], 2 a still, 3 a colour. */
    @Volatile var mode = 0
    @Volatile var stillW = 1
    @Volatile var stillH = 1
    @Volatile var picW = 1280
    @Volatile var picH = 720
    @Volatile var layout: String? = null
    /** A still to put on the GPU on the next frame. */
    @Volatile var pendingStill: android.graphics.Bitmap? = null
    /** Null: follows the settings (image.*, color.rgb). */
    @Volatile var frozen: Look? = null
    /** A 360 picture: whether it has been turned (HeadTracker.aim) since it came, and how (radians; the heading it was aimed at). */
    @Volatile var aimed = false
    /** What the recording said for this picture (degrees: yaw, pitch; carry flags); null: the settings (image.heading_*, image.carry_*). */
    @Volatile var heading: FloatArray? = null
    @Volatile var carryYaw: Boolean? = null
    @Volatile var carryPitch: Boolean? = null
    @Volatile var aimYaw = 0f
    @Volatile var aimPitch = 0f
    @Volatile var aimHeadYaw = 0f
    @Volatile var aimHeadPitch = 0f
    internal var oesTex = 0
    internal var stillTex = 0
    internal var texture: SurfaceTexture? = null
    @Volatile var surface: Surface? = null; internal set
    @Volatile internal var frameAvailable = false
    /** A new surface is wanted, made on the next frame ([StereoRenderer.renewSurface]). */
    @Volatile internal var renewWanted = false
    internal val texMatrix = FloatArray(16)

    /** Empty again: black, no still held. */
    fun clear() {
        mode = 0; frozen = null; layout = null; aimed = false; heading = null; carryYaw = null; carryPitch = null
        if (stillW > 1 || stillH > 1) pendingStill = android.graphics.Bitmap.createBitmap(1, 1, android.graphics.Bitmap.Config.ARGB_8888)
        stillW = 1; stillH = 1
    }
}

/** The shape of a picture's frame: how its layout splits into eyes. */
private class Geo(val layout: String, vw: Int, vh: Int) {
    /** A 360 picture (equirectangular, one picture for both eyes). */
    val equirect = layout.startsWith("eq")
    /** A 180 picture: the front half of the sphere (the frame is that half only; the rest is black). */
    val half = layout.startsWith("eq180")
    /** A 360 session's flat or 3D picture: 16:9 eyes side by side along the top of a taller frame. */
    val packed = layout == "psbs"
    val sideBySide = layout == "sbs" || layout == "hsbs" || layout == "eqsbs" || layout == "eq180sbs" || packed
    val topBottom = layout == "tb" || layout == "htb" || layout == "eqtb" || layout == "eq180tb"
    val subW = if (sideBySide) 0.5f else 1f
    val subH = if (topBottom) 0.5f else if (packed) minOf(1f, vw * 0.5f * 9f / 16f / vh) else 1f
    val aspect = when (layout) {
        "psbs" -> 16f / 9f
        "sbs" -> vw * 0.5f / vh
        "tb" -> vw / (vh * 0.5f)
        else -> vw.toFloat() / vh // mono, and half-* formats stretch back to full
    }
}
