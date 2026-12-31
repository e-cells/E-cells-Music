package com.muye.ecells.music

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.AttributeSet
import android.util.TypedValue
import android.view.MotionEvent
import android.view.View
import android.view.animation.DecelerateInterpolator
import kotlin.math.abs
import kotlin.math.max

/**
 * 锁屏多行平滑滚动歌词视图（参考酷狗音乐 / 网易云音乐锁屏滚动体验）。
 *
 * 特性：
 * - 支持自定义高亮句字号（16~32sp），非高亮句与译文自动按比例协调缩放；
 * - 支持高亮配色、居中/左对齐、译文开关；
 * - 换句时 350ms 缓动平滑滚动至垂直居中；
 * - 上下边缘透明渐隐遮罩（DST_OUT 离屏合成，兼容模糊封面与纯黑背景）；
 * - 支持手指上下拖拽浏览上下文，松手 3 秒无操作自动回弹至当前句。
 */
class LockScreenLyricView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : View(context, attrs, defStyleAttr) {

    private data class MeasuredEntry(
        val mainLayout: StaticLayout,
        val transLayout: StaticLayout?,
        val topY: Float,
        val height: Float,
    ) {
        val centerY: Float get() = topY + height / 2f
    }

    private val highlightPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }
    private val normalPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(115, 255, 255, 255)
        typeface = Typeface.DEFAULT
    }
    private val highlightTransPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(215, 255, 255, 255)
        typeface = Typeface.DEFAULT
    }
    private val normalTransPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(92, 255, 255, 255)
        typeface = Typeface.DEFAULT
    }
    private val emptyPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(150, 255, 255, 255)
        textAlign = Paint.Align.CENTER
    }
    private val fadePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OUT)
    }

    private var topFadeShader: LinearGradient? = null
    private var bottomFadeShader: LinearGradient? = null
    private var fadeHeightPx = 0f

    private var lyrics: List<LyricsOverlayService.LyricLineData> = emptyList()
    private var entries: MutableList<MeasuredEntry> = mutableListOf()
    private var currentLineIndex: Int = -1

    // 外观配置
    private var fontSizeSp: Float = LockScreenLyricSettingsData.DEFAULT_FONT_SIZE
    private var highlightColor: Int = LockScreenLyricSettingsData.DEFAULT_HIGHLIGHT_COLOR
    private var alignment: String = LockScreenLyricSettingsData.ALIGN_CENTER
    private var showTranslation: Boolean = true

    // 滚动状态
    private var scrollOffsetY: Float = 0f
    private var totalContentHeight: Float = 0f
    private var scrollAnimator: ValueAnimator? = null

    // 用户手势上下浏览状态
    private var isUserDragging = false
    val isDragging: Boolean get() = isUserDragging
    private var lastTouchX = 0f
    private var lastTouchY = 0f
    private var touchSlopPx = dpToPx(8f)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val snapBackRunnable = Runnable {
        isUserDragging = false
        scrollToLine(currentLineIndex, animate = true)
    }

    init {
        applyTextMetrics()
        emptyPaint.textSize = spToPx(16f)
    }

    fun setLyrics(newLyrics: List<LyricsOverlayService.LyricLineData>, activeIndex: Int = -1) {
        lyrics = newLyrics
        currentLineIndex = activeIndex.coerceIn(-1, newLyrics.lastIndex)
        rebuildLayouts()
        scrollToLine(currentLineIndex, animate = false)
        invalidate()
    }

    fun updateCurrentLine(index: Int, animate: Boolean = true) {
        val clamped = index.coerceIn(-1, lyrics.lastIndex)
        if (clamped == currentLineIndex) return
        val oldIndex = currentLineIndex
        currentLineIndex = clamped
        // 仅增量重建变化的上一句与当前句 StaticLayout，避免换句时全量重排整首歌词。
        if (oldIndex >= 0 || clamped >= 0) {
            updateChangedLineLayouts(oldIndex, clamped)
        }
        if (!isUserDragging) {
            scrollToLine(currentLineIndex, animate = animate)
        }
        invalidate()
    }

    /** 息屏时暂停滚动动画与回弹计时，避免黑屏后台空转耗电。 */
    fun pauseAnimations() {
        scrollAnimator?.cancel()
        scrollAnimator = null
        mainHandler.removeCallbacks(snapBackRunnable)
    }

    fun applySettings(settings: LockScreenLyricSettingsData) {
        val changed = fontSizeSp != settings.fontSize ||
            highlightColor != settings.highlightColor ||
            alignment != settings.alignment ||
            showTranslation != settings.showTranslation
        if (!changed) return

        fontSizeSp = settings.fontSize
        highlightColor = settings.highlightColor
        alignment = settings.alignment
        showTranslation = settings.showTranslation
        applyTextMetrics()
        rebuildLayouts()
        if (!isUserDragging) {
            scrollToLine(currentLineIndex, animate = false)
        }
        invalidate()
    }

    private fun applyTextMetrics() {
        val mainPx = spToPx(fontSizeSp)
        val normalPx = spToPx(max(13f, fontSizeSp * 0.76f))
        val transPx = spToPx(max(12f, fontSizeSp * 0.68f))

        highlightPaint.textSize = mainPx
        highlightPaint.color = highlightColor

        normalPaint.textSize = normalPx
        normalPaint.color = Color.argb(115, 255, 255, 255)

        highlightTransPaint.textSize = transPx
        highlightTransPaint.color = Color.argb(
            210,
            Color.red(highlightColor),
            Color.green(highlightColor),
            Color.blue(highlightColor)
        )

        normalTransPaint.textSize = transPx
        normalTransPaint.color = Color.argb(90, 255, 255, 255)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (w > 0 && h > 0) {
            fadeHeightPx = (h * 0.16f).coerceIn(dpToPx(36f), dpToPx(84f))
            topFadeShader = LinearGradient(
                0f, 0f, 0f, fadeHeightPx,
                intArrayOf(Color.BLACK, Color.TRANSPARENT),
                floatArrayOf(0f, 1f),
                Shader.TileMode.CLAMP
            )
            bottomFadeShader = LinearGradient(
                0f, h - fadeHeightPx, 0f, h.toFloat(),
                intArrayOf(Color.TRANSPARENT, Color.BLACK),
                floatArrayOf(0f, 1f),
                Shader.TileMode.CLAMP
            )
            rebuildLayouts()
            scrollToLine(currentLineIndex, animate = false)
        }
    }

    private fun rebuildLayouts() {
        val availWidth = (width - paddingLeft - paddingRight).coerceAtLeast(1)
        if (availWidth <= 1 || lyrics.isEmpty()) {
            entries = mutableListOf()
            totalContentHeight = 0f
            return
        }

        val layoutAlign = currentLayoutAlignment()
        val itemSpacing = dpToPx(20f)
        val transGap = dpToPx(5f)

        val built = ArrayList<MeasuredEntry>(lyrics.size)
        var cursorY = 0f
        for (i in lyrics.indices) {
            val entry = buildEntry(i, availWidth, layoutAlign, transGap, cursorY)
            built.add(entry)
            cursorY += entry.height + itemSpacing
        }
        entries = built
        totalContentHeight = (cursorY - itemSpacing).coerceAtLeast(0f)
    }

    /** 增量更新变化的 1~2 行布局并顺延更新后续行 topY。 */
    private fun updateChangedLineLayouts(oldIndex: Int, newIndex: Int) {
        val availWidth = (width - paddingLeft - paddingRight).coerceAtLeast(1)
        if (availWidth <= 1 || entries.size != lyrics.size) {
            rebuildLayouts()
            return
        }
        val layoutAlign = currentLayoutAlignment()
        val itemSpacing = dpToPx(20f)
        val transGap = dpToPx(5f)

        if (oldIndex in entries.indices) {
            entries[oldIndex] = buildEntry(
                oldIndex, availWidth, layoutAlign, transGap, entries[oldIndex].topY
            )
        }
        if (newIndex in entries.indices) {
            entries[newIndex] = buildEntry(
                newIndex, availWidth, layoutAlign, transGap, entries[newIndex].topY
            )
        }

        val startIdx = when {
            oldIndex >= 0 && newIndex >= 0 -> minOf(oldIndex, newIndex)
            oldIndex >= 0 -> oldIndex
            newIndex >= 0 -> newIndex
            else -> return
        }
        var cursorY = if (startIdx == 0) 0f else entries[startIdx - 1].let { it.topY + it.height + itemSpacing }
        for (i in startIdx until entries.size) {
            val e = entries[i]
            if (e.topY != cursorY) {
                entries[i] = e.copy(topY = cursorY)
            }
            cursorY += e.height + itemSpacing
        }
        totalContentHeight = (cursorY - itemSpacing).coerceAtLeast(0f)
    }

    private fun currentLayoutAlignment(): Layout.Alignment =
        if (alignment == LockScreenLyricSettingsData.ALIGN_LEFT) {
            Layout.Alignment.ALIGN_NORMAL
        } else {
            Layout.Alignment.ALIGN_CENTER
        }

    private fun buildEntry(
        index: Int,
        availWidth: Int,
        layoutAlign: Layout.Alignment,
        transGap: Float,
        topY: Float,
    ): MeasuredEntry {
        val line = lyrics[index]
        val isCurrent = index == currentLineIndex
        val mainText = line.text.ifBlank { "···" }
        val mainLayout = StaticLayout.Builder.obtain(
            mainText,
            0,
            mainText.length,
            if (isCurrent) highlightPaint else normalPaint,
            availWidth
        )
            .setAlignment(layoutAlign)
            .setLineSpacing(dpToPx(3f), 1.0f)
            .setIncludePad(false)
            .build()

        val transText = if (showTranslation) line.translation.trim() else ""
        val transLayout = if (transText.isNotEmpty()) {
            StaticLayout.Builder.obtain(
                transText,
                0,
                transText.length,
                if (isCurrent) highlightTransPaint else normalTransPaint,
                availWidth
            )
                .setAlignment(layoutAlign)
                .setLineSpacing(dpToPx(2f), 1.0f)
                .setIncludePad(false)
                .build()
        } else {
            null
        }

        val entryHeight = mainLayout.height.toFloat() +
            (if (transLayout != null) transGap + transLayout.height.toFloat() else 0f)
        return MeasuredEntry(
            mainLayout = mainLayout,
            transLayout = transLayout,
            topY = topY,
            height = entryHeight
        )
    }

    private fun scrollToLine(index: Int, animate: Boolean) {
        if (entries.isEmpty()) {
            scrollOffsetY = 0f
            return
        }
        val safeIdx = if (index in entries.indices) index else 0
        val targetOffset = entries[safeIdx].centerY

        scrollAnimator?.cancel()
        if (!animate || abs(targetOffset - scrollOffsetY) < 1f) {
            scrollOffsetY = targetOffset
            invalidate()
            return
        }

        scrollAnimator = ValueAnimator.ofFloat(scrollOffsetY, targetOffset).apply {
            duration = 350L
            interpolator = DecelerateInterpolator(2.0f)
            addUpdateListener { anim ->
                scrollOffsetY = anim.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        if (entries.isEmpty()) {
            val cy = h / 2f - (emptyPaint.descent() + emptyPaint.ascent()) / 2f
            canvas.drawText("暂无歌词", w / 2f, cy, emptyPaint)
            return
        }

        val saveCount = canvas.saveLayer(0f, 0f, w, h, null)
        val centerY = h / 2f
        val transGap = dpToPx(5f)

        canvas.save()
        canvas.translate(paddingLeft.toFloat(), centerY - scrollOffsetY)
        for (i in entries.indices) {
            val entry = entries[i]
            val drawTop = centerY - scrollOffsetY + entry.topY
            val drawBottom = drawTop + entry.height
            // 仅绘制视口可见范围内的歌词行
            if (drawBottom < -dpToPx(24f) || drawTop > h + dpToPx(24f)) continue

            canvas.save()
            canvas.translate(0f, entry.topY)
            entry.mainLayout.draw(canvas)
            entry.transLayout?.let { trans ->
                canvas.translate(0f, entry.mainLayout.height + transGap)
                trans.draw(canvas)
            }
            canvas.restore()
        }
        canvas.restore()

        // 顶部与底部透明渐隐遮罩
        topFadeShader?.let { shader ->
            fadePaint.shader = shader
            canvas.drawRect(0f, 0f, w, fadeHeightPx, fadePaint)
        }
        bottomFadeShader?.let { shader ->
            fadePaint.shader = shader
            canvas.drawRect(0f, h - fadeHeightPx, w, h, fadePaint)
        }
        fadePaint.shader = null
        canvas.restoreToCount(saveCount)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (entries.isEmpty()) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastTouchX = event.x
                lastTouchY = event.y
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                val dx = event.x - lastTouchX
                val dy = event.y - lastTouchY
                if (!isUserDragging && abs(dy) > touchSlopPx && abs(dy) > abs(dx) * 1.2f) {
                    isUserDragging = true
                    scrollAnimator?.cancel()
                    mainHandler.removeCallbacks(snapBackRunnable)
                    parent?.requestDisallowInterceptTouchEvent(true)
                }
                if (isUserDragging) {
                    scrollOffsetY = (scrollOffsetY - dy).coerceIn(0f, totalContentHeight)
                    lastTouchX = event.x
                    lastTouchY = event.y
                    invalidate()
                    return true
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (isUserDragging) {
                    parent?.requestDisallowInterceptTouchEvent(false)
                    mainHandler.removeCallbacks(snapBackRunnable)
                    mainHandler.postDelayed(snapBackRunnable, 3000L)
                    return true
                }
            }
        }
        return super.onTouchEvent(event)
    }

    override fun onDetachedFromWindow() {
        scrollAnimator?.cancel()
        scrollAnimator = null
        mainHandler.removeCallbacks(snapBackRunnable)
        super.onDetachedFromWindow()
    }

    private fun spToPx(sp: Float): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics)

    private fun dpToPx(dp: Float): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, dp, resources.displayMetrics)
}
