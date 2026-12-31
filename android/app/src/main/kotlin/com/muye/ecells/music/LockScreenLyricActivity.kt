package com.muye.ecells.music

import android.animation.ObjectAnimator
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Outline
import android.graphics.RenderEffect
import android.graphics.Shader
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max

/**
 * 全屏原生锁屏歌词页面（参考酷狗音乐 / 网易云音乐锁屏体验）。
 *
 * 支持 3 套样式：
 * - classic（经典滚动）：封面高斯模糊背景 + 居中大时钟 + 大面积多行平滑滚动歌词；
 * - vinyl（唱片封面）：封面模糊背景 + 居中圆形旋转专辑封面 + 紧凑多行滚动歌词；
 * - minimal（极简纯黑）：纯黑 OLED 省电背景 + 靠左大号时钟与曲目 + 宽敞滚动歌词。
 */
class LockScreenLyricActivity : Activity(), LockScreenLyricManager.ActivityListener {

    companion object {
        private const val TAG = "LockScreenLyricAct"
        const val EXTRA_PREVIEW = "extra_preview"
        private const val RENDER_ADVANCE_MS = 40L
        private const val MIN_POLL_MS = 16L
        private const val MAX_COVER_DECODE_PX = 512
    }

    private lateinit var rootView: FrameLayout
    private lateinit var bgImageView: ImageView
    private lateinit var bgScrimView: View
    private lateinit var contentContainer: LinearLayout
    private lateinit var clockContainer: LinearLayout
    private lateinit var timeText: TextView
    private lateinit var dateText: TextView
    private lateinit var closeBtn: ImageButton
    private lateinit var vinylContainer: FrameLayout
    private lateinit var vinylCoverImage: ImageView
    private lateinit var trackInfoContainer: LinearLayout
    private lateinit var songTitleText: TextView
    private lateinit var songArtistText: TextView
    private lateinit var lyricView: LockScreenLyricView
    private lateinit var prevBtn: ImageButton
    private lateinit var playPauseBtn: ImageButton
    private lateinit var nextBtn: ImageButton
    private lateinit var unlockHintText: TextView

    private val mainHandler = Handler(Looper.getMainLooper())
    private val imageExecutor = Executors.newSingleThreadExecutor()
    private val timeFormat = SimpleDateFormat("HH:mm", Locale.getDefault())
    private val dateFormat = SimpleDateFormat("M月d日 EEEE", Locale.CHINA)

    private var lyricTimerRunnable: Runnable? = null
    private var currentLineIndex: Int = -1
    private var loadedCoverKey: String? = null
    private var vinylRotationAnimator: ObjectAnimator? = null
    private var timeReceiverRegistered = false
    private var screenStateReceiverRegistered = false
    private var isScreenInteractive = true
    private var isPreviewMode = false

    // 右滑解锁手势状态
    private var swipeStartX = 0f
    private var swipeStartY = 0f
    private var isSwipingRight = false
    private var gestureLockedToVertical = false
    private var velocityTracker: VelocityTracker? = null
    private var swipeSlopPx = 0f

    private val timeTickReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            updateClockDisplay()
        }
    }

    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    isScreenInteractive = false
                    stopLyricTimer()
                    pauseVinylAnimation()
                    lyricView.pauseAnimations()
                }
                Intent.ACTION_SCREEN_ON -> {
                    isScreenInteractive = true
                    updateClockDisplay()
                    syncCurrentLineNow()
                    if (LockScreenLyricManager.isPlaying) {
                        startLyricTimer()
                    }
                    updateVinylAnimation()
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        LockScreenLyricManager.init(this)

        configureLockScreenWindow()
        setContentView(R.layout.activity_lock_screen_lyric)

        swipeSlopPx = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP, 12f, resources.displayMetrics
        )

        bindViews()
        applyWindowInsets()
        setupVinylOutline()
        setupControls()
        applyPreviewMode(intent?.getBooleanExtra(EXTRA_PREVIEW, false) == true)
        updateClockDisplay()
        applySettingsToUi()
        syncAllFromManager()

        LockScreenLyricManager.attachActivity(this)
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        setIntent(intent)
        applyPreviewMode(intent?.getBooleanExtra(EXTRA_PREVIEW, false) == true)
        applySettingsToUi()
        syncAllFromManager()
    }

    private fun applyPreviewMode(preview: Boolean) {
        isPreviewMode = preview
        unlockHintText.text = if (preview) "右滑退出预览  ››" else "右滑解锁  ››"
    }

    private fun applyWindowInsets() {
        val baseStart = contentContainer.paddingStart
        val baseEnd = contentContainer.paddingEnd
        val baseTop = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP, 18f, resources.displayMetrics
        ).toInt()
        val baseBottom = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP, 18f, resources.displayMetrics
        ).toInt()

        ViewCompat.setOnApplyWindowInsetsListener(contentContainer) { view, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
            )
            view.setPaddingRelative(
                baseStart + bars.left,
                baseTop + bars.top,
                baseEnd + bars.right,
                baseBottom + bars.bottom
            )
            insets
        }
        ViewCompat.requestApplyInsets(contentContainer)
    }

    private fun configureLockScreenWindow() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
        }
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = (
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            )
    }

    private fun bindViews() {
        rootView = findViewById(R.id.lock_root)
        bgImageView = findViewById(R.id.lock_bg_image)
        bgScrimView = findViewById(R.id.lock_bg_scrim)
        contentContainer = findViewById(R.id.lock_content_container)
        clockContainer = findViewById(R.id.lock_clock_container)
        timeText = findViewById(R.id.lock_time_text)
        dateText = findViewById(R.id.lock_date_text)
        closeBtn = findViewById(R.id.lock_btn_close)
        vinylContainer = findViewById(R.id.lock_vinyl_container)
        vinylCoverImage = findViewById(R.id.lock_vinyl_cover)
        trackInfoContainer = findViewById(R.id.lock_track_info_container)
        songTitleText = findViewById(R.id.lock_song_title)
        songArtistText = findViewById(R.id.lock_song_artist)
        lyricView = findViewById(R.id.lock_lyric_view)
        prevBtn = findViewById(R.id.lock_btn_prev)
        playPauseBtn = findViewById(R.id.lock_btn_play_pause)
        nextBtn = findViewById(R.id.lock_btn_next)
        unlockHintText = findViewById(R.id.lock_unlock_hint)
    }

    private fun setupVinylOutline() {
        vinylCoverImage.outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                outline.setOval(0, 0, view.width, view.height)
            }
        }
        vinylCoverImage.clipToOutline = true

        vinylRotationAnimator = ObjectAnimator.ofFloat(vinylCoverImage, View.ROTATION, 0f, 360f).apply {
            duration = 24000L
            repeatCount = ObjectAnimator.INFINITE
            interpolator = LinearInterpolator()
        }
    }

    private fun setupControls() {
        closeBtn.setOnClickListener { finishWithoutAnimation() }
        prevBtn.setOnClickListener {
            LockScreenLyricManager.dispatchPlaybackAction("previous")
        }
        playPauseBtn.setOnClickListener {
            LockScreenLyricManager.dispatchPlaybackAction("togglePlay")
        }
        nextBtn.setOnClickListener {
            LockScreenLyricManager.dispatchPlaybackAction("next")
        }
    }

    override fun onResume() {
        super.onResume()
        // 锁屏歌词页在前台时，临时隐藏桌面歌词悬浮窗，避免两者重叠遮挡。
        LyricsOverlayService.instance?.setTemporarilyHiddenForLockScreen(true)
        isScreenInteractive = (getSystemService(Context.POWER_SERVICE) as? PowerManager)
            ?.isInteractive != false
        registerTimeTickReceiver()
        registerScreenStateReceiver()
        updateClockDisplay()
        syncAllFromManager()
        if (isScreenInteractive) {
            startLyricTimer()
            updateVinylAnimation()
        } else {
            stopLyricTimer()
            pauseVinylAnimation()
        }
    }

    override fun onPause() {
        super.onPause()
        stopLyricTimer()
        pauseVinylAnimation()
        lyricView.pauseAnimations()
        unregisterTimeTickReceiver()
        unregisterScreenStateReceiver()
        LyricsOverlayService.instance?.setTemporarilyHiddenForLockScreen(false)
    }

    override fun onDestroy() {
        stopLyricTimer()
        vinylRotationAnimator?.cancel()
        vinylRotationAnimator = null
        unregisterTimeTickReceiver()
        unregisterScreenStateReceiver()
        LyricsOverlayService.instance?.setTemporarilyHiddenForLockScreen(false)
        LockScreenLyricManager.detachActivity(this)
        imageExecutor.shutdownNow()
        super.onDestroy()
    }

    // ── LockScreenLyricManager.ActivityListener ──

    override fun onTrackUpdated() {
        updateTrackDisplay()
    }

    override fun onLyricsUpdated() {
        val pos = LockScreenLyricManager.currentPlaybackPosition()
        currentLineIndex = LockScreenLyricManager.findLineIndex(pos)
        lyricView.setLyrics(LockScreenLyricManager.lyrics, currentLineIndex)
        updatePlaybackControlsUi()
        if (isScreenInteractive) {
            startLyricTimer()
        }
    }

    override fun onPlaybackStateUpdated() {
        updatePlaybackControlsUi()
        updateVinylAnimation()
        val pos = LockScreenLyricManager.currentPlaybackPosition()
        val newIndex = LockScreenLyricManager.findLineIndex(pos)
        currentLineIndex = newIndex
        lyricView.updateCurrentLine(newIndex, animate = isScreenInteractive)
        if (LockScreenLyricManager.isPlaying && isScreenInteractive) {
            startLyricTimer()
        } else {
            stopLyricTimer()
        }
    }

    private fun syncCurrentLineNow() {
        val pos = LockScreenLyricManager.currentPlaybackPosition()
        val newIndex = LockScreenLyricManager.findLineIndex(pos)
        if (newIndex != currentLineIndex) {
            currentLineIndex = newIndex
            lyricView.updateCurrentLine(newIndex, animate = false)
        }
    }

    override fun onSettingsUpdated() {
        applySettingsToUi()
    }

    override fun onDismissRequested() {
        finishWithoutAnimation()
    }

    // ── UI 更新 ──

    private fun syncAllFromManager() {
        updateTrackDisplay()
        val pos = LockScreenLyricManager.currentPlaybackPosition()
        currentLineIndex = LockScreenLyricManager.findLineIndex(pos)
        lyricView.setLyrics(LockScreenLyricManager.lyrics, currentLineIndex)
        updatePlaybackControlsUi()
    }

    private fun updateClockDisplay() {
        val now = Date()
        timeText.text = timeFormat.format(now)
        dateText.text = dateFormat.format(now)
    }

    private fun updateTrackDisplay() {
        songTitleText.text = LockScreenLyricManager.title.ifBlank { "易格音乐" }
        songArtistText.text = LockScreenLyricManager.artist
        songArtistText.visibility =
            if (LockScreenLyricManager.artist.isBlank()) View.GONE else View.VISIBLE
        loadCoverIfNeeded(LockScreenLyricManager.coverUrl)
    }

    private fun updatePlaybackControlsUi() {
        val playing = LockScreenLyricManager.isPlaying
        playPauseBtn.setImageResource(
            if (playing) R.drawable.ic_lock_pause else R.drawable.ic_lock_play
        )
    }

    private fun applySettingsToUi() {
        val s = LockScreenLyricManager.settings
        lyricView.applySettings(s)

        when (s.style) {
            LockScreenLyricSettingsData.STYLE_MINIMAL -> {
                rootView.setBackgroundColor(Color.BLACK)
                bgImageView.visibility = View.GONE
                bgScrimView.visibility = View.GONE
                vinylContainer.visibility = View.GONE
                clockContainer.gravity = Gravity.START
                trackInfoContainer.gravity = Gravity.START
                timeText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 52f)
            }
            LockScreenLyricSettingsData.STYLE_VINYL -> {
                rootView.setBackgroundColor(Color.parseColor("#FF0A0A0D"))
                bgImageView.visibility = View.VISIBLE
                bgScrimView.visibility = View.VISIBLE
                bgScrimView.setBackgroundColor(Color.parseColor("#B3000000"))
                vinylContainer.visibility = View.VISIBLE
                clockContainer.gravity = Gravity.CENTER_HORIZONTAL
                trackInfoContainer.gravity = Gravity.CENTER_HORIZONTAL
                timeText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 38f)
            }
            else -> {
                // classic（经典滚动）
                rootView.setBackgroundColor(Color.parseColor("#FF0A0A0D"))
                bgImageView.visibility = View.VISIBLE
                bgScrimView.visibility = View.VISIBLE
                bgScrimView.setBackgroundColor(Color.parseColor("#A6000000"))
                vinylContainer.visibility = View.GONE
                clockContainer.gravity = Gravity.CENTER_HORIZONTAL
                trackInfoContainer.gravity = Gravity.CENTER_HORIZONTAL
                timeText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 54f)
            }
        }
        updateVinylAnimation()
    }

    private fun updateVinylAnimation() {
        val anim = vinylRotationAnimator ?: return
        val isVinylVisible =
            LockScreenLyricManager.settings.style == LockScreenLyricSettingsData.STYLE_VINYL
        if (isScreenInteractive && isVinylVisible && LockScreenLyricManager.isPlaying) {
            if (!anim.isStarted) {
                anim.start()
            } else if (anim.isPaused) {
                anim.resume()
            }
        } else if (anim.isRunning) {
            anim.pause()
        }
    }

    private fun pauseVinylAnimation() {
        vinylRotationAnimator?.let { anim ->
            if (anim.isRunning) anim.pause()
        }
    }

    // ── 封面异步加载与高斯模糊 ──

    private fun loadCoverIfNeeded(coverUrl: String?) {
        val key = coverUrl?.trim().orEmpty()
        if (key == loadedCoverKey) return
        loadedCoverKey = key
        if (key.isEmpty()) {
            bgImageView.setImageDrawable(null)
            vinylCoverImage.setImageResource(R.mipmap.ic_launcher)
            return
        }

        imageExecutor.execute {
            val bitmap = decodeCoverBitmap(key)
            val blurred = if (bitmap != null && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
                fastBlurBitmap(bitmap)
            } else {
                bitmap
            }
            mainHandler.post {
                if (isFinishing || isDestroyed || key != loadedCoverKey) return@post
                if (bitmap != null) {
                    vinylCoverImage.setImageBitmap(bitmap)
                    bgImageView.setImageBitmap(blurred)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        bgImageView.setRenderEffect(
                            RenderEffect.createBlurEffect(45f, 45f, Shader.TileMode.CLAMP)
                        )
                    }
                } else {
                    bgImageView.setImageDrawable(null)
                    vinylCoverImage.setImageResource(R.mipmap.ic_launcher)
                }
            }
        }
    }

    private fun decodeCoverBitmap(source: String): Bitmap? {
        return runCatching {
            if (source.startsWith("http://", ignoreCase = true) ||
                source.startsWith("https://", ignoreCase = true)
            ) {
                val conn = (URL(source).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 5000
                    readTimeout = 5000
                    instanceFollowRedirects = true
                }
                try {
                    val bytes = conn.inputStream.use { it.readBytes() }
                    decodeSampledBitmapFromBytes(bytes, MAX_COVER_DECODE_PX)
                } finally {
                    conn.disconnect()
                }
            } else {
                val path = source.removePrefix("file://")
                val file = File(path)
                if (file.exists()) {
                    decodeSampledBitmapFromFile(file.absolutePath, MAX_COVER_DECODE_PX)
                } else {
                    null
                }
            }
        }.onFailure {
            Log.w(TAG, "加载锁屏封面失败: ${it.message}")
        }.getOrNull()
    }

    private fun decodeSampledBitmapFromBytes(bytes: ByteArray, maxDimPx: Int): Bitmap? {
        if (bytes.isEmpty()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val opts = BitmapFactory.Options().apply {
            inSampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, maxDimPx)
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }

    private fun decodeSampledBitmapFromFile(path: String, maxDimPx: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        val opts = BitmapFactory.Options().apply {
            inSampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, maxDimPx)
        }
        return BitmapFactory.decodeFile(path, opts)
    }

    private fun computeInSampleSize(width: Int, height: Int, maxDimPx: Int): Int {
        var sampleSize = 1
        val maxSide = max(width, height)
        if (maxSide > maxDimPx && maxDimPx > 0) {
            while (maxSide / (sampleSize * 2) >= maxDimPx) {
                sampleSize *= 2
            }
        }
        return sampleSize
    }

    /** API 26-30 轻量模糊兜底：缩小后做一次 3x3 盒式模糊，低内存且足够柔和。 */
    private fun fastBlurBitmap(src: Bitmap): Bitmap {
        val targetW = (src.width / 12).coerceIn(24, 96)
        val targetH = (src.height / 12).coerceIn(24, 96)
        val small = Bitmap.createScaledBitmap(src, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        small.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        val out = IntArray(pixels.size)
        for (y in 0 until targetH) {
            for (x in 0 until targetW) {
                var r = 0
                var g = 0
                var b = 0
                var count = 0
                for (dy in -2..2) {
                    val ny = (y + dy).coerceIn(0, targetH - 1)
                    val row = ny * targetW
                    for (dx in -2..2) {
                        val nx = (x + dx).coerceIn(0, targetW - 1)
                        val c = pixels[row + nx]
                        r += Color.red(c)
                        g += Color.green(c)
                        b += Color.blue(c)
                        count++
                    }
                }
                out[y * targetW + x] = Color.rgb(r / count, g / count, b / count)
            }
        }
        small.setPixels(out, 0, targetW, 0, 0, targetW, targetH)
        return small
    }

    // ── 原生歌词定时引擎 ──

    private fun startLyricTimer() {
        stopLyricTimer()
        if (!isScreenInteractive || !LockScreenLyricManager.isPlaying || LockScreenLyricManager.lyrics.isEmpty()) {
            return
        }
        val runnable = object : Runnable {
            override fun run() {
                if (isScreenInteractive && LockScreenLyricManager.isPlaying && LockScreenLyricManager.lyrics.isNotEmpty()) {
                    val pos = LockScreenLyricManager.currentPlaybackPosition()
                    val newIndex = LockScreenLyricManager.findLineIndex(pos)
                    if (newIndex != currentLineIndex) {
                        currentLineIndex = newIndex
                        lyricView.updateCurrentLine(newIndex, animate = true)
                    }
                    mainHandler.postDelayed(this, computeNextDelay())
                }
            }
        }
        lyricTimerRunnable = runnable
        mainHandler.post(runnable)
    }

    private fun computeNextDelay(): Long {
        val list = LockScreenLyricManager.lyrics
        val nextIdx = currentLineIndex + 1
        if (nextIdx >= list.size) return 2000L
        val pos = LockScreenLyricManager.currentPlaybackPosition()
        val timeUntilNext = list[nextIdx].timeMs - pos
        if (timeUntilNext <= 0L) return MIN_POLL_MS
        val speed = LockScreenLyricManager.playbackSpeed.coerceAtLeast(0.5)
        val realDelay = (timeUntilNext / speed).toLong()
        return (realDelay - RENDER_ADVANCE_MS).coerceAtLeast(MIN_POLL_MS)
    }

    private fun stopLyricTimer() {
        lyricTimerRunnable?.let { mainHandler.removeCallbacks(it) }
        lyricTimerRunnable = null
    }

    // ── 全屏右滑解锁手势 ──

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                swipeStartX = ev.rawX
                swipeStartY = ev.rawY
                isSwipingRight = false
                gestureLockedToVertical = false
                velocityTracker?.recycle()
                velocityTracker = VelocityTracker.obtain().apply { addMovement(ev) }
            }
            MotionEvent.ACTION_MOVE -> {
                velocityTracker?.addMovement(ev)
                val dx = ev.rawX - swipeStartX
                val dy = ev.rawY - swipeStartY
                // 一旦判定为垂直滑动（或歌词视图已接管拖动），本轮手势锁定为垂直方向，不再误触发右滑解锁。
                if (!isSwipingRight && (lyricView.isDragging ||
                        (abs(dy) > swipeSlopPx && abs(dy) > abs(dx) * 1.2f))
                ) {
                    gestureLockedToVertical = true
                }
                if (!gestureLockedToVertical && !isSwipingRight &&
                    dx > swipeSlopPx && abs(dx) > abs(dy) * 1.4f
                ) {
                    isSwipingRight = true
                    // 向子视图补发 ACTION_CANCEL，清理按钮按压态或歌词触摸状态。
                    val cancelEvent = MotionEvent.obtain(ev).apply {
                        action = MotionEvent.ACTION_CANCEL
                    }
                    super.dispatchTouchEvent(cancelEvent)
                    cancelEvent.recycle()
                }
                if (isSwipingRight) {
                    val clampedDx = dx.coerceAtLeast(0f)
                    val screenW = rootView.width.coerceAtLeast(1).toFloat()
                    contentContainer.translationX = clampedDx
                    val progress = (clampedDx / screenW).coerceIn(0f, 1f)
                    rootView.alpha = 1f - progress * 0.65f
                    return true
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                gestureLockedToVertical = false
                if (isSwipingRight) {
                    velocityTracker?.computeCurrentVelocity(1000)
                    val vx = velocityTracker?.xVelocity ?: 0f
                    velocityTracker?.recycle()
                    velocityTracker = null
                    val screenW = rootView.width.coerceAtLeast(1).toFloat()
                    val shouldDismiss =
                        contentContainer.translationX > screenW * 0.28f || vx > 900f
                    isSwipingRight = false
                    if (shouldDismiss) {
                        contentContainer.animate()
                            .translationX(screenW)
                            .setDuration(180L)
                            .withEndAction { dismissBySwipeUnlock() }
                            .start()
                        rootView.animate().alpha(0f).setDuration(180L).start()
                    } else {
                        contentContainer.animate().translationX(0f).setDuration(180L).start()
                        rootView.animate().alpha(1f).setDuration(180L).start()
                    }
                    return true
                }
                velocityTracker?.recycle()
                velocityTracker = null
            }
        }
        return super.dispatchTouchEvent(ev)
    }

    /** 右滑解锁：正式锁屏时联动系统 Keyguard 解锁，预览模式仅直接关闭。 */
    private fun dismissBySwipeUnlock() {
        if (!isPreviewMode && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            if (km?.isKeyguardLocked == true) {
                runCatching { km.requestDismissKeyguard(this, null) }
            }
        }
        finishWithoutAnimation()
    }

    private fun finishWithoutAnimation() {
        if (isFinishing) return
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    private fun registerScreenStateReceiver() {
        if (screenStateReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        runCatching {
            ContextCompat.registerReceiver(
                this,
                screenStateReceiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            screenStateReceiverRegistered = true
        }
    }

    private fun unregisterScreenStateReceiver() {
        if (!screenStateReceiverRegistered) return
        runCatching { unregisterReceiver(screenStateReceiver) }
        screenStateReceiverRegistered = false
    }

    private fun registerTimeTickReceiver() {
        if (timeReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_TIME_TICK)
            addAction(Intent.ACTION_TIME_CHANGED)
        }
        runCatching {
            ContextCompat.registerReceiver(
                this,
                timeTickReceiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            timeReceiverRegistered = true
        }
    }

    private fun unregisterTimeTickReceiver() {
        if (!timeReceiverRegistered) return
        runCatching { unregisterReceiver(timeTickReceiver) }
        timeReceiverRegistered = false
    }
}
