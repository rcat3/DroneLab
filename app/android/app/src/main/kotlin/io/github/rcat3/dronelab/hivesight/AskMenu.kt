package io.github.rcat3.dronelab.hivesight

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.opengl.GLES20
import android.opengl.GLUtils
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import java.nio.FloatBuffer
import kotlin.math.max
import kotlin.math.min

/**
 * A choice put to the viewer ([Asking]), drawn in the headset and picked by looking at an option (see [Gaze]).
 *
 * The options are flat panels fixed in the world, laid out in front of the way the viewer faces when they appear; only
 * the small reticle in the middle of the view moves with the head, and turns into a filling ring while it rests on an
 * option. They are drawn the way [Words] draws a phrase (a plane in 3D through the lens, so each eye sees it at its own
 * place) after the picture and the words.
 *
 * Two threads use it. The player's calls [open], [close] and [takePicked] (and a controller's [confirm] and [moveFocus]);
 * the renderer's calls [update] and [drawEye] each frame, and does all the drawing and the textures.
 */
class AskMenu(
    private val head: () -> HeadTracker?,
    /** An option was picked (the view gives a buzz). */
    private val onPick: () -> Unit = {},
) {
    private val lock = Any()
    private var pending: Asking? = null
    private var closeReq = false
    private var confirmReq = false
    private var moveReq = 0

    private var titleReq: String? = null

    @Volatile private var pickedIndex = -1

    /** Nothing is asked, or on its way up or down. */
    val idle: Boolean get() = asking == null && synchronized(lock) { pending == null && !closeReq }

    /** Whether there is a head sensor to look with: without one a choice can't be put. */
    fun available(): Boolean = head()?.available == true

    /** Puts [a] up. */
    fun open(a: Asking) = synchronized(lock) { pending = a; closeReq = false; pickedIndex = -1; titleReq = null }

    /** Changes what is written above the options that are up. */
    fun retitle(text: String) = synchronized(lock) { titleReq = text }

    /** Takes it down (it fades out). */
    fun close() = synchronized(lock) { pending = null; closeReq = true }

    /** The option picked, as its `index` in the cue's options, once; -1 if none has been. */
    fun takePicked(): Int { val i = pickedIndex; pickedIndex = -1; return i }

    /** A controller's Confirm. */
    fun confirm() = synchronized(lock) { confirmReq = true }

    /** A controller moves the highlight on ([delta] 1) or back (-1). */
    fun moveFocus(delta: Int) = synchronized(lock) { moveReq += delta }

    // ---------------------------------------------------------------------------------------- the renderer's side

    private var asking: Asking? = null
    private var gaze: Gaze? = null
    private var options: List<GazeOption>? = null
    private var tex = IntArray(0)
    private var texDirty = false
    private var alpha = 0f
    private var out = false
    private var pickHold = 0f
    private var lastRecenters = 0
    private var focusLevel = FloatArray(0)
    private var flash = 0f

    // Where each panel is this frame, in the lens's space: centre, axes (right, up, normal as columns), half size
    private var centre = FloatArray(0)
    private var axes = FloatArray(0)
    private var half = FloatArray(0)

    // The question above the options, if the choice has one: one more panel, after theirs
    private var question: GazeOption? = null
    private var questionBmp: Bitmap? = null
    private var title: String? = null // in place of the choice's question (see retitle)
    private var faced = 0f to 0f // the way the viewer faced when the options were laid out

    private var program = 0
    private val u = HashMap<String, Int>()

    fun onSurfaceCreated(build: (String, String) -> Int) {
        program = build(VERT, FRAG)
        for (n in UNIFORMS) u[n] = GLES20.glGetUniformLocation(program, n)
        // A new context has none of the textures: they are made again
        tex = IntArray(0)
        if (asking != null) texDirty = true
    }

    /** One frame's step, on the render thread: takes what the player asked, moves the gaze and works out where the panels are. */
    fun update(dt: Float) {
        var fresh: Asking? = null
        var closing = false
        var confirm = false
        var move = 0
        var named: String? = null
        synchronized(lock) {
            named = titleReq; titleReq = null
            fresh = pending; pending = null
            closing = closeReq; closeReq = false
            confirm = confirmReq; confirmReq = false
            move = moveReq; moveReq = 0
        }
        fresh?.let { begin(it) }
        val a = asking ?: return
        val h = head() ?: return
        if (closing) closeAfterHold = true

        if (options == null) {
            if (!h.ready) return
            layOut(a, h)
        }
        if (h.recenters != lastRecenters) layOut(a, h) // the viewer took where they face as straight ahead: the options come with them
        named?.let { title = it; putQuestion(a) }
        val opts = options ?: return
        val g = gaze ?: return

        if (closeAfterHold && pickHold <= 0f) out = true
        alpha = if (out) max(0f, alpha - dt / FADE_OUT_S) else min(1f, alpha + dt / FADE_IN_S)
        if (out && alpha <= 0f) { release(); return }

        if (g.picked >= 0) {
            pickHold = max(0f, pickHold - dt)
            flash = min(1f, flash + dt * 6f)
            if (pickHold <= 0f && a.options[g.picked].stays) { g.again(); flash = 0f }
        } else if (!out) {
            if (move != 0) g.move(if (move > 0) 1 else -1, opts.size)
            val m = h.matrix()
            val look = floatArrayOf(-m[2], -m[5], -m[8])
            var p = g.update(dt, look, opts)
            if (p < 0 && confirm) p = g.confirm()
            if (p >= 0) {
                pickHold = if (a.options[p].stays) STAY_HOLD_S else PICK_HOLD_S
                pickedIndex = opts[p].index
                onPick()
            }
        }
        place(h, g, dt)
    }

    private var closeAfterHold = false

    private fun begin(a: Asking) {
        release()
        asking = a
        gaze = Gaze(a.dwell.toFloat(), manual = a.manual)
        options = null
        texDirty = true
        alpha = 0f; out = false; pickHold = 0f; flash = 0f; closeAfterHold = false
        title = null
        // The sensor runs from here on (and stays on: see HeadTracker.want)
        head()?.want()
    }

    private fun release() {
        if (tex.isNotEmpty() && tex[0] != 0) GLES20.glDeleteTextures(tex.size, tex, 0)
        tex = IntArray(0)
        asking = null; gaze = null; options = null; alpha = 0f; out = false
        question = null; questionBmp?.recycle(); questionBmp = null
    }

    private fun layOut(a: Asking, h: HeadTracker) {
        val (yaw, pitch) = h.facing()
        options = GazeLayout.place(a.options, a.layout, yaw, pitch, a.yaw.toFloat(), a.pitch.toFloat(), a.size.toFloat())
        lastRecenters = h.recenters
        gaze = Gaze(a.dwell.toFloat(), manual = a.manual)
        focusLevel = FloatArray(a.options.size + 1) // (one over, for the question)
        centre = FloatArray(3 * focusLevel.size)
        axes = FloatArray(9 * focusLevel.size)
        half = FloatArray(2 * focusLevel.size)
        faced = yaw to pitch
        putQuestion(a)
    }

    /** Makes the question's picture and places it over the options; its variables are filled in as it goes up. */
    private fun putQuestion(a: Asking) {
        val opts = options ?: return
        questionBmp?.recycle()
        questionBmp = (title ?: Vars.render(a.question)).trim().take(QUESTION_MOST).takeIf { it.isNotEmpty() }?.let { questionContent(it) }
        question = questionBmp?.let {
            GazeLayout.question(opts, faced.first, faced.second, it.width.toFloat() / it.height, a.yaw.toFloat(), a.pitch.toFloat(), a.size.toFloat())
        }
        texDirty = true
    }

    /** Where each panel is in the lens's space (x right, y up, z forward) this frame, from where the head points. */
    private fun place(h: HeadTracker, g: Gaze, dt: Float) {
        val opts = options ?: return
        val m = h.matrix()
        // world -> the head's frame (the transpose of the head's matrix), then z flipped: the lens looks along +z
        fun w(x: Float, y: Float, z: Float, k: Int, o: FloatArray) {
            o[k] = m[0] * x + m[3] * y + m[6] * z
            o[k + 1] = m[1] * x + m[4] * y + m[7] * z
            o[k + 2] = -(m[2] * x + m[5] * y + m[8] * z)
        }
        for ((i, o) in (opts + listOfNotNull(question)).withIndex()) {
            focusLevel[i] += ((if (g.focus == i) 1f else 0f) - focusLevel[i]) * min(1f, dt * 10f)
            w(o.fwd[0] * DIST, o.fwd[1] * DIST, o.fwd[2] * DIST, 3 * i, centre)
            w(o.right[0], o.right[1], o.right[2], 9 * i, axes)
            w(o.up[0], o.up[1], o.up[2], 9 * i + 3, axes)
            w(-o.normal[0], -o.normal[1], -o.normal[2], 9 * i + 6, axes)
            val s = 1f + 0.07f * focusLevel[i]
            half[2 * i] = o.halfW * DIST * s
            half[2 * i + 1] = o.halfH * DIST * s
        }
        if (texDirty) buildTextures()
    }

    // ----------------------------------------------------------------------------------------------- the textures

    private fun buildTextures() {
        val a = asking ?: return
        if (tex.isNotEmpty() && tex[0] != 0) GLES20.glDeleteTextures(tex.size, tex, 0)
        val pictures = a.options.map { content(it) } + listOfNotNull(questionBmp?.copy(Bitmap.Config.ARGB_8888, false))
        tex = IntArray(pictures.size)
        GLES20.glGenTextures(tex.size, tex, 0)
        for ((i, bmp) in pictures.withIndex()) {
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex[i])
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
            bmp.recycle()
        }
        texDirty = false
    }

    /** A panel's picture: its icon and/or label, white on clear (the shader draws the plate). 2:1, like the panel. */
    private fun content(o: AskedOption): Bitmap {
        val bmp = Bitmap.createBitmap(TEX_W, TEX_H, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val icon = o.icon
        val hasLabel = o.label.isNotBlank()
        if (icon != null) {
            if (hasLabel) AskIcons.draw(c, icon, TEX_H * 0.5f, TEX_H * 0.5f, TEX_H * 0.27f, paint)
            else AskIcons.draw(c, icon, TEX_W / 2f, TEX_H / 2f, TEX_H * 0.32f, paint)
        }
        if (hasLabel) {
            val left = if (icon != null) TEX_H * 0.95f else TEX_W * 0.07f
            val width = (TEX_W * 0.95f - left).toInt()
            val tp = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                color = 0xFFFFFFFF.toInt(); typeface = Typeface.DEFAULT_BOLD
                setShadowLayer(4f, 0f, 0f, 0xCC000000.toInt())
            }
            var size = 78f
            var lay: StaticLayout
            while (true) {
                tp.textSize = size
                lay = StaticLayout.Builder.obtain(o.label, 0, o.label.length, tp, width)
                    .setAlignment(Layout.Alignment.ALIGN_CENTER).setMaxLines(2).setEllipsize(TextUtils.TruncateAt.END).build()
                if ((lay.height <= TEX_H * 0.8f && lay.lineCount <= 2 && !truncated(lay, o.label)) || size <= 30f) break
                size *= 0.9f
            }
            c.save()
            c.translate(left, (TEX_H - lay.height) / 2f)
            lay.draw(c)
            c.restore()
        }
        return bmp
    }

    /** The question's picture: white on clear, as tall as its words need. */
    private fun questionContent(text: String): Bitmap {
        val width = QUESTION_W - 2 * QUESTION_PAD
        val tp = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFFFFFFFF.toInt(); typeface = Typeface.DEFAULT_BOLD
            setShadowLayer(4f, 0f, 0f, 0xCC000000.toInt())
        }
        var size = 64f
        var lay: StaticLayout
        while (true) {
            tp.textSize = size
            lay = StaticLayout.Builder.obtain(text, 0, text.length, tp, width)
                .setAlignment(Layout.Alignment.ALIGN_CENTER).setMaxLines(QUESTION_LINES).setEllipsize(TextUtils.TruncateAt.END).build()
            if (!truncated(lay, text) || size <= 42f) break
            size *= 0.9f
        }
        val bmp = Bitmap.createBitmap(QUESTION_W, lay.height + 2 * QUESTION_PAD, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.translate(QUESTION_PAD.toFloat(), QUESTION_PAD.toFloat())
        lay.draw(c)
        return bmp
    }

    private fun truncated(l: StaticLayout, text: String): Boolean {
        var n = 0
        for (i in 0 until l.lineCount) n += l.getLineEnd(i) - l.getLineStart(i)
        return n < text.length || (l.lineCount > 0 && l.getEllipsisCount(l.lineCount - 1) > 0)
    }

    // ---------------------------------------------------------------------------------------------------- drawing

    /** Draws the panels and the reticle for one eye, over what is there (as [Words.drawEye] does). [sign] is +1 for the left eye. */
    fun drawEye(quad: FloatBuffer, originX: Float, lensX: Float, lensY: Float, radius: Float, k1: Float, k2: Float, sign: Float) {
        val a = asking ?: return
        val g = gaze ?: return
        if (options == null || tex.size != a.options.size + (if (question != null) 1 else 0) || alpha <= 0.002f) return
        GLES20.glUseProgram(program)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        val pos = GLES20.glGetAttribLocation(program, "aPos")
        GLES20.glEnableVertexAttribArray(pos)
        GLES20.glVertexAttribPointer(pos, 2, GLES20.GL_FLOAT, false, 0, quad)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glUniform1i(u["uTex"]!!, 0)
        GLES20.glUniform2f(u["uOrigin"]!!, originX, 0f)
        GLES20.glUniform2f(u["uLens"]!!, lensX, lensY)
        GLES20.glUniform1f(u["uR"]!!, radius)
        GLES20.glUniform2f(u["uK"]!!, k1, k2)
        GLES20.glUniform1f(u["uEyeX"]!!, -sign * Words.EYE_HALF)
        for (i in tex.indices) {
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex[i])
            GLES20.glUniform3f(u["uC"]!!, centre[3 * i], centre[3 * i + 1], centre[3 * i + 2])
            GLES20.glUniformMatrix3fv(u["uRot"]!!, 1, false, axes, 9 * i)
            GLES20.glUniform2f(u["uHalf"]!!, half[2 * i], half[2 * i + 1])
            val sel = if (g.picked == i) flash else 0f
            val passed = g.picked >= 0 && g.picked != i && i < a.options.size // the question does not dim
            GLES20.glUniform4f(u["uA"]!!, alpha, focusLevel[i], 0f, 0f)
            GLES20.glUniform4f(u["uTint"]!!, sel, if (passed) 1f else 0f, 0f, 0f)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        }
        // The reticle: straight ahead of the eye, at the panels' depth
        if (g.manual) { GLES20.glDisableVertexAttribArray(pos); GLES20.glDisable(GLES20.GL_BLEND); return }
        GLES20.glUniform3f(u["uC"]!!, 0f, 0f, DIST)
        GLES20.glUniformMatrix3fv(u["uRot"]!!, 1, false, IDENTITY, 0)
        GLES20.glUniform2f(u["uHalf"]!!, RETICLE * DIST, RETICLE * DIST)
        GLES20.glUniform4f(u["uA"]!!, alpha, if (g.focus >= 0 && g.progress > 0f) 1f else 0f, g.progress, 1f)
        GLES20.glUniform4f(u["uTint"]!!, 0f, 0f, 0f, 0f)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(pos)
        GLES20.glDisable(GLES20.GL_BLEND)
    }

    companion object {
        /** How far the panels are, in the lens space's units (2 m or so; [Words.EYE_HALF] is half the eyes' distance in them). */
        const val DIST = 4f

        /** The reticle's half size, as a tan angle. */
        private const val RETICLE = 0.05f
        private const val TEX_W = 512
        private const val TEX_H = 256
        private const val QUESTION_W = 1024
        private const val QUESTION_PAD = 36
        private const val QUESTION_LINES = 6
        private const val QUESTION_MOST = 400 // (letters, once its variables are filled in)
        private const val FADE_IN_S = 0.3f
        private const val FADE_OUT_S = 0.25f

        /** How long a picked option stays up, lit, before they all fade. */
        private const val PICK_HOLD_S = 0.35f
        private const val STAY_HOLD_S = 0.15f // one that stays up can be picked again sooner
        private val IDENTITY = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)

        private val UNIFORMS = listOf("uTex", "uOrigin", "uLens", "uR", "uK", "uEyeX", "uC", "uRot", "uHalf", "uA", "uTint")

        private const val VERT = """
            attribute vec2 aPos;
            void main() { gl_Position = vec4(aPos, 0.0, 1.0); }
        """

        // The same lens space as the words: the pixel's ray through the eye meets the panel's plane in 3D
        private const val FRAG = """
            precision highp float;
            uniform sampler2D uTex;
            uniform vec2 uOrigin;
            uniform vec2 uLens;
            uniform float uR;
            uniform vec2 uK;
            uniform float uEyeX;
            uniform vec3 uC;
            uniform mat3 uRot;       // columns: the plane's x, y and normal
            uniform vec2 uHalf;
            uniform vec4 uA;         // alpha, focus (0..1), ring progress, kind (0 panel, 1 reticle)
            uniform vec4 uTint;      // panel: picked flash, another one was picked

            float sdBox(vec2 p, vec2 b, float r) {
                vec2 d = abs(p) - b + r;
                return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
            }

            void main() {
                vec2 p = (gl_FragCoord.xy - uOrigin - uLens) / uR;
                float r2 = dot(p, p);
                vec2 q = p * (1.0 + uK.x * r2 + uK.y * r2 * r2);
                vec3 o = vec3(uEyeX, 0.0, 0.0);
                vec3 d = vec3(q, 1.0);
                vec3 n = uRot[2];
                float nd = dot(n, d);
                if (abs(nd) < 1e-4) discard;
                float t = dot(n, uC - o) / nd;
                if (t <= 0.0) discard;
                vec3 pt = o + t * d - uC;
                vec2 l = vec2(dot(uRot[0], pt), dot(uRot[1], pt));
                vec2 uv = vec2(0.5 + l.x / (2.0 * uHalf.x), 0.5 - l.y / (2.0 * uHalf.y));
                if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) discard;

                if (uA.w < 0.5) {
                    vec2 c = (uv - 0.5) * 2.0 * uHalf;
                    float rc = 0.35 * uHalf.y;
                    float dd = sdBox(c, uHalf, rc);
                    if (dd > 0.0) discard;
                    float fo = uA.y;
                    vec3 base = mix(vec3(0.02, 0.03, 0.06), vec3(0.04, 0.14, 0.22), fo);
                    float pa = mix(0.68, 0.82, fo);
                    vec3 col = base * pa;
                    float a = pa;
                    float bm = smoothstep(-0.075 * uHalf.y, -0.045 * uHalf.y, dd);
                    vec3 bc = mix(vec3(0.5), vec3(0.55, 0.95, 1.0), fo);
                    col = mix(col, bc, bm);
                    a = mix(a, 1.0, bm);
                    vec4 tx = texture2D(uTex, uv);
                    col = tx.rgb + col * (1.0 - tx.a);
                    a = tx.a + a * (1.0 - tx.a);
                    col = mix(col, vec3(1.0), uTint.x * 0.45);
                    float al = uA.x * (1.0 - 0.7 * uTint.y * 1.0);
                    gl_FragColor = vec4(col, a) * al;
                } else {
                    vec2 c = (uv - 0.5) * 2.0;
                    float r = length(c);
                    if (r > 1.0) discard;
                    float dot0 = 1.0 - smoothstep(0.13, 0.17, r);
                    float halo = (1.0 - smoothstep(0.19, 0.3, r)) * 0.55;
                    vec4 res = vec4(vec3(1.0) * dot0, dot0 + halo * (1.0 - dot0));
                    float ring = smoothstep(0.68, 0.72, r) * (1.0 - smoothstep(0.9, 0.94, r));
                    float shade = smoothstep(0.6, 0.66, r) * (1.0 - smoothstep(0.94, 1.0, r)) * 0.45;
                    float ang = atan(c.x, -c.y);
                    if (ang < 0.0) ang += 6.2831853;
                    ang /= 6.2831853;
                    float on = step(ang, uA.z);
                    float act = uA.y;
                    vec3 rc2 = mix(vec3(0.75), vec3(0.45, 1.0, 0.95), on);
                    float ra = ring * act * (0.4 + 0.6 * on);
                    res = vec4(rc2 * ra, ra) + res * (1.0 - ra);
                    res = vec4(0.0, 0.0, 0.0, shade * act) + res * (1.0 - shade * act);
                    gl_FragColor = res * uA.x;
                }
            }
        """
    }
}
