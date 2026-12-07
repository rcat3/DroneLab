package io.github.rcat3.dronelab.hivesight

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import kotlin.math.cos
import kotlin.math.sin

/**
 * The built-in icons of a choice put to the viewer ([STORY_ICONS]): each drawn in white as a few strokes and shapes,
 * centred on ([cx], [cy]) and fitting a circle of radius [r]. They are drawn, not fonts, so they look the same on every phone.
 */
object AskIcons {
    fun draw(c: Canvas, name: String, cx: Float, cy: Float, r: Float, paint: Paint) {
        val p = Paint(paint)
        p.color = 0xFFFFFFFF.toInt()
        p.strokeCap = Paint.Cap.ROUND
        p.strokeJoin = Paint.Join.ROUND
        val line = r * 0.24f
        fun stroke() { p.style = Paint.Style.STROKE; p.strokeWidth = line }
        fun fill() { p.style = Paint.Style.FILL }
        c.save()
        c.translate(cx, cy)
        when (name) {
            "yes" -> { stroke(); c.drawPath(path(-0.62f, 0.05f, -0.2f, 0.5f, 0.66f, -0.45f, r = r), p) }
            "no" -> { stroke(); c.drawLine(-0.5f * r, -0.5f * r, 0.5f * r, 0.5f * r, p); c.drawLine(0.5f * r, -0.5f * r, -0.5f * r, 0.5f * r, p) }
            "right", "left", "up", "down" -> {
                c.rotate(when (name) { "left" -> 180f; "up" -> -90f; "down" -> 90f; else -> 0f })
                stroke()
                c.drawLine(-0.7f * r, 0f, 0.65f * r, 0f, p)
                c.drawPath(path(0.1f, -0.55f, 0.7f, 0f, 0.1f, 0.55f, r = r), p)
            }
            "door" -> {
                stroke()
                c.drawRoundRect(RectF(-0.45f * r, -0.8f * r, 0.45f * r, 0.8f * r), r * 0.1f, r * 0.1f, p)
                fill(); c.drawCircle(0.22f * r, 0.05f * r, r * 0.1f, p)
            }
            "heart" -> {
                fill()
                val h = Path()
                h.moveTo(0f, 0.75f * r)
                h.cubicTo(-1.1f * r, -0.05f * r, -0.75f * r, -0.85f * r, 0f, -0.35f * r)
                h.cubicTo(0.75f * r, -0.85f * r, 1.1f * r, -0.05f * r, 0f, 0.75f * r)
                h.close()
                c.drawPath(h, p)
            }
            "star" -> {
                fill()
                val s = Path()
                for (i in 0 until 10) {
                    val a = -Math.PI / 2 + i * Math.PI / 5
                    val rr = if (i % 2 == 0) r else r * 0.42f
                    val x = (cos(a) * rr).toFloat(); val y = (sin(a) * rr).toFloat()
                    if (i == 0) s.moveTo(x, y) else s.lineTo(x, y)
                }
                s.close()
                c.drawPath(s, p)
            }
            "stop" -> { fill(); c.drawRoundRect(RectF(-0.7f * r, -0.7f * r, 0.7f * r, 0.7f * r), r * 0.15f, r * 0.15f, p) }
            "play" -> { fill(); c.drawPath(path(-0.5f, -0.75f, 0.8f, 0f, -0.5f, 0.75f, r = r, close = true), p) }
            else -> { // question
                fill()
                p.textAlign = Paint.Align.CENTER
                p.typeface = android.graphics.Typeface.DEFAULT_BOLD
                p.textSize = r * 2.1f
                c.drawText("?", 0f, r * 0.72f, p)
            }
        }
        c.restore()
    }

    private fun path(vararg v: Float, r: Float, close: Boolean = false): Path {
        val p = Path()
        for (i in 0 until v.size / 2) {
            if (i == 0) p.moveTo(v[0] * r, v[1] * r) else p.lineTo(v[2 * i] * r, v[2 * i + 1] * r)
        }
        if (close) p.close()
        return p
    }
}
