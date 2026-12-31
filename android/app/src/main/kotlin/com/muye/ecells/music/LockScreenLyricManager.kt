package com.muye.ecells.music

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import java.lang.ref.WeakReference

/**
 * 锁屏歌词配置快照（与 Flutter 侧 LockScreenLyricSettings 对齐）。
 */
data class LockScreenLyricSettingsData(
    val style: String = STYLE_CLASSIC,
    val fontSize: Float = DEFAULT_FONT_SIZE,
    val highlightColor: Int = DEFAULT_HIGHLIGHT_COLOR,
    val alignment: String = ALIGN_CENTER,
    val showTranslation: Boolean = true,
) {
    companion object {
        const val STYLE_CLASSIC = "classic"
        const val STYLE_VINYL = "vinyl"
        const val STYLE_MINIMAL = "minimal"

        const val ALIGN_CENTER = "center"
        const val ALIGN_LEFT = "left"

        const val FONT_SIZE_MIN = 16f
        const val FONT_SIZE_MAX = 32f
        const val DEFAULT_FONT_SIZE = 22f
        const val DEFAULT_HIGHLIGHT_COLOR = Color.WHITE

        val VALID_STYLES = setOf(STYLE_CLASSIC, STYLE_VINYL, STYLE_MINIMAL)
        val VALID_ALIGNMENTS = setOf(ALIGN_CENTER, ALIGN_LEFT)
    }
}

/**
 * Android 锁屏歌词全局单例管理器。
 *
 * 职责：
 * - 独立于 MainActivity 生命周期，依托 applicationContext 监听系统息屏（SCREEN_OFF）
 *   与解锁（USER_PRESENT）广播；
 * - 持有当前曲目信息、整首歌词列表、单调时钟播放锚点与锁屏样式配置；
 * - 息屏且正在播放时自动拉起 LockScreenLyricActivity，解锁后自动关闭；
 * - 将锁屏页的播控按钮动作转发回 Flutter（PlayerController）。
 */
object LockScreenLyricManager {
    private const val TAG = "LockScreenLyric"
    private const val PREFS_NAME = "lock_screen_lyric_prefs"

    interface ActivityListener {
        fun onTrackUpdated()
        fun onLyricsUpdated()
        fun onPlaybackStateUpdated()
        fun onSettingsUpdated()
        fun onDismissRequested()
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private var prefs: SharedPreferences? = null
    private var receiverRegistered = false

    @Volatile
    var isEnabled: Boolean = false
        private set

    @Volatile
    var title: String = ""
        private set

    @Volatile
    var artist: String = ""
        private set

    @Volatile
    var coverUrl: String? = null
        private set

    @Volatile
    var lyrics: List<LyricsOverlayService.LyricLineData> = emptyList()
        private set

    @Volatile
    var isPlaying: Boolean = false
        private set

    @Volatile
    var basePlaybackMs: Long = 0L
        private set

    @Volatile
    var baseElapsedMs: Long = 0L
        private set

    @Volatile
    var playbackSpeed: Double = 1.0
        private set

    @Volatile
    var settings: LockScreenLyricSettingsData = LockScreenLyricSettingsData()
        private set

    private var activeActivityRef: WeakReference<ActivityListener>? = null

    /** 锁屏页播控按钮（previous / togglePlay / next）回调，由 MainActivity 注入。 */
    @Volatile
    var playbackActionListener: ((String) -> Unit)? = null

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    if (isEnabled && isPlaying && title.isNotEmpty()) {
                        Log.i(TAG, "SCREEN_OFF while playing -> launching LockScreenLyricActivity")
                        launchLockScreenActivity()
                    }
                }
                Intent.ACTION_USER_PRESENT -> {
                    Log.i(TAG, "USER_PRESENT -> dismissing LockScreenLyricActivity")
                    mainHandler.post {
                        activeActivityRef?.get()?.onDismissRequested()
                    }
                }
            }
        }
    }

    fun init(context: Context) {
        if (appContext != null) return
        val app = context.applicationContext
        appContext = app
        val sp = app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs = sp
        settings = LockScreenLyricSettingsData(
            style = sp.getString("style", LockScreenLyricSettingsData.STYLE_CLASSIC)
                ?.takeIf { it in LockScreenLyricSettingsData.VALID_STYLES }
                ?: LockScreenLyricSettingsData.STYLE_CLASSIC,
            fontSize = sp.getFloat("font_size", LockScreenLyricSettingsData.DEFAULT_FONT_SIZE)
                .coerceIn(
                    LockScreenLyricSettingsData.FONT_SIZE_MIN,
                    LockScreenLyricSettingsData.FONT_SIZE_MAX
                ),
            highlightColor = sp.getInt(
                "highlight_color",
                LockScreenLyricSettingsData.DEFAULT_HIGHLIGHT_COLOR
            ),
            alignment = sp.getString("alignment", LockScreenLyricSettingsData.ALIGN_CENTER)
                ?.takeIf { it in LockScreenLyricSettingsData.VALID_ALIGNMENTS }
                ?: LockScreenLyricSettingsData.ALIGN_CENTER,
            showTranslation = sp.getBoolean("show_translation", true),
        )
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        init(context)
        isEnabled = enabled
        prefs?.edit()?.putBoolean("enabled", enabled)?.apply()
        if (enabled) {
            registerScreenReceiver()
        } else {
            unregisterScreenReceiver()
            mainHandler.post {
                activeActivityRef?.get()?.onDismissRequested()
            }
        }
        Log.i(TAG, "LockScreenLyric enabled=$enabled")
    }

    fun updateTrack(context: Context, newTitle: String, newArtist: String, newCoverUrl: String?) {
        init(context)
        title = newTitle
        artist = newArtist
        coverUrl = newCoverUrl
        mainHandler.post {
            activeActivityRef?.get()?.onTrackUpdated()
        }
    }

    fun loadLyrics(
        context: Context,
        newLyrics: List<LyricsOverlayService.LyricLineData>,
        currentTimeMs: Long,
        playing: Boolean,
        speed: Double = playbackSpeed,
    ) {
        init(context)
        lyrics = newLyrics
        basePlaybackMs = currentTimeMs.coerceAtLeast(0L)
        baseElapsedMs = SystemClock.elapsedRealtime()
        isPlaying = playing
        playbackSpeed = speed.coerceIn(0.5, 3.0)
        mainHandler.post {
            activeActivityRef?.get()?.onLyricsUpdated()
        }
    }

    fun setPlaybackState(
        context: Context,
        playing: Boolean,
        currentTimeMs: Long,
        speed: Double = playbackSpeed,
    ) {
        init(context)
        isPlaying = playing
        basePlaybackMs = currentTimeMs.coerceAtLeast(0L)
        baseElapsedMs = SystemClock.elapsedRealtime()
        playbackSpeed = speed.coerceIn(0.5, 3.0)
        mainHandler.post {
            activeActivityRef?.get()?.onPlaybackStateUpdated()
        }
    }

    fun setPlaybackSpeed(context: Context, speed: Double) {
        init(context)
        val clamped = speed.coerceIn(0.5, 3.0)
        if (kotlin.math.abs(playbackSpeed - clamped) < 0.001) return
        // 先按旧倍速结算当前位置，再切换倍速锚点，避免时间跳变。
        basePlaybackMs = currentPlaybackPosition()
        baseElapsedMs = SystemClock.elapsedRealtime()
        playbackSpeed = clamped
        mainHandler.post {
            activeActivityRef?.get()?.onPlaybackStateUpdated()
        }
    }

    fun seekTo(context: Context, currentTimeMs: Long) {
        init(context)
        basePlaybackMs = currentTimeMs.coerceAtLeast(0L)
        baseElapsedMs = SystemClock.elapsedRealtime()
        mainHandler.post {
            activeActivityRef?.get()?.onPlaybackStateUpdated()
        }
    }

    fun calibratePosition(context: Context, currentTimeMs: Long) {
        init(context)
        basePlaybackMs = currentTimeMs.coerceAtLeast(0L)
        baseElapsedMs = SystemClock.elapsedRealtime()
    }

    fun updateSettings(
        context: Context,
        style: String?,
        fontSize: Float?,
        highlightColor: Int?,
        alignment: String?,
        showTranslation: Boolean?,
    ) {
        init(context)
        val current = settings
        val next = LockScreenLyricSettingsData(
            style = if (style != null && style in LockScreenLyricSettingsData.VALID_STYLES) {
                style
            } else {
                current.style
            },
            fontSize = fontSize?.coerceIn(
                LockScreenLyricSettingsData.FONT_SIZE_MIN,
                LockScreenLyricSettingsData.FONT_SIZE_MAX
            ) ?: current.fontSize,
            highlightColor = highlightColor ?: current.highlightColor,
            alignment = if (alignment != null && alignment in LockScreenLyricSettingsData.VALID_ALIGNMENTS) {
                alignment
            } else {
                current.alignment
            },
            showTranslation = showTranslation ?: current.showTranslation,
        )
        settings = next
        prefs?.edit()
            ?.putString("style", next.style)
            ?.putFloat("font_size", next.fontSize)
            ?.putInt("highlight_color", next.highlightColor)
            ?.putString("alignment", next.alignment)
            ?.putBoolean("show_translation", next.showTranslation)
            ?.apply()
        mainHandler.post {
            activeActivityRef?.get()?.onSettingsUpdated()
        }
    }

    fun currentPlaybackPosition(): Long {
        if (!isPlaying) return basePlaybackMs
        val elapsed = (SystemClock.elapsedRealtime() - baseElapsedMs).coerceAtLeast(0L)
        val delta = (elapsed * playbackSpeed).toLong()
        return (basePlaybackMs + delta).coerceAtLeast(0L)
    }

    /** 二分查找：最后一条 timeMs <= timeMs 的行下标（无则 -1）。 */
    fun findLineIndex(timeMs: Long): Int {
        val list = lyrics
        var lo = 0
        var hi = list.size - 1
        var result = -1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            if (list[mid].timeMs <= timeMs) {
                result = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return result
    }

    fun attachActivity(listener: ActivityListener) {
        activeActivityRef = WeakReference(listener)
    }

    fun detachActivity(listener: ActivityListener) {
        if (activeActivityRef?.get() === listener) {
            activeActivityRef = null
        }
    }

    fun dispatchPlaybackAction(action: String) {
        playbackActionListener?.invoke(action)
    }

    /** 设置页「全屏实时预览」入口：直接拉起锁屏页供所见即所得调整。 */
    fun showPreview(context: Context) {
        init(context)
        launchLockScreenActivity(isPreview = true)
    }

    private fun registerScreenReceiver() {
        if (receiverRegistered) return
        val ctx = appContext ?: return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        runCatching {
            ContextCompat.registerReceiver(
                ctx,
                screenReceiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            receiverRegistered = true
        }.onFailure {
            Log.w(TAG, "注册锁屏广播失败: ${it.message}")
        }
    }

    private fun unregisterScreenReceiver() {
        if (!receiverRegistered) return
        val ctx = appContext ?: return
        runCatching {
            ctx.unregisterReceiver(screenReceiver)
        }.onFailure {
            Log.w(TAG, "注销锁屏广播失败: ${it.message}")
        }
        receiverRegistered = false
    }

    private fun launchLockScreenActivity(isPreview: Boolean = false) {
        val ctx = appContext ?: return
        val intent = Intent(ctx, LockScreenLyricActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS or
                    Intent.FLAG_ACTIVITY_NO_ANIMATION or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
            putExtra(LockScreenLyricActivity.EXTRA_PREVIEW, isPreview)
        }
        runCatching {
            ctx.startActivity(intent)
        }.onFailure {
            Log.w(TAG, "启动 LockScreenLyricActivity 失败: ${it.message}")
        }
    }
}
