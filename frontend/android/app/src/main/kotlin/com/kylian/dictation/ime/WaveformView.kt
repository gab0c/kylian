package com.kylian.dictation.ime

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.util.AttributeSet
import android.view.View
import com.kylian.dictation.R
import kotlin.math.PI
import kotlin.math.sin

/** Recent microphone loudness, newest on the right. While transcribing it shows a gentle pulse. */
class WaveformView(context: Context, attributes: AttributeSet?) : View(context, attributes) {
    enum class Style { QUIET, LEVELS, PULSE }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND }
    private val levels = FloatArray(BAR_COUNT)
    private val accent = context.getColor(R.color.panel_accent)
    private val muted = context.getColor(R.color.panel_text_muted)
    private var phase = 0f

    var style = Style.QUIET
        set(value) {
            if (field == value) return
            field = value
            levels.fill(0f)
            invalidate()
        }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    fun push(level: Float) {
        if (style != Style.LEVELS) return
        levels.copyInto(levels, 0, 1)
        levels[BAR_COUNT - 1] = level
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val step = width / BAR_COUNT.toFloat()
        val thickness = (step * 0.5f).coerceAtMost(4 * resources.displayMetrics.density)
        paint.strokeWidth = thickness
        paint.color = if (style == Style.QUIET) muted else accent
        paint.alpha = if (style == Style.QUIET) 110 else 255
        val middle = height / 2f
        val reach = middle - thickness
        for (index in 0 until BAR_COUNT) {
            val level = when (style) {
                Style.QUIET -> 0f
                Style.LEVELS -> levels[index]
                Style.PULSE -> 0.18f + 0.16f * sin(phase + index * 4 * PI.toFloat() / BAR_COUNT)
            }
            val x = step * (index + 0.5f)
            val half = (reach * level).coerceAtLeast(0.5f)
            canvas.drawLine(x, middle - half, x, middle + half, paint)
        }
        if (style == Style.PULSE) {
            phase -= 0.12f
            postInvalidateOnAnimation()
        }
    }

    private companion object {
        const val BAR_COUNT = 48
    }
}
