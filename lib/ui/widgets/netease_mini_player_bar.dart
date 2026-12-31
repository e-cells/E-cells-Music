import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import '../netease_theme_extension.dart';
import '../player/player_route.dart';
import 'artwork.dart';
import 'marquee_text.dart';
import 'queue_sheet.dart';

/// 网易云经典吸底全宽迷你播放条。
///
/// 布局对齐经典网易云移动版与 PC 端底栏质感：
/// - 高度 56dp、实底 `bgSurface` + 顶部 0.8px 发丝边框（零 BackdropFilter，保障低端机/车机满帧）；
/// - 左侧 40dp 旋转黑胶小圆盘（播放匀速旋转、暂停停驻、退后台冻结）；
/// - 中间单行「歌名 - 歌手」平滑跑马灯，支持左滑下一首、右滑上一首；
/// - 右侧圆形进度环播放/暂停键 + 播放队列按钮。
class NeteaseMiniPlayerBar extends StatefulWidget {
  const NeteaseMiniPlayerBar({
    super.key,
    required this.player,
    required this.auth,
    this.includeBottomSafeArea = false,
  });

  final PlayerController player;
  final AuthController auth;

  /// 二级页面吸底时（无底部 Tab 栏）传 true，自动避让系统手势导航条。
  final bool includeBottomSafeArea;

  @override
  State<NeteaseMiniPlayerBar> createState() => _NeteaseMiniPlayerBarState();
}

class _NeteaseMiniPlayerBarState extends State<NeteaseMiniPlayerBar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _spinController;
  bool _appHidden = false;
  double _dragDx = 0;

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 24),
    );
    WidgetsBinding.instance.addObserver(this);
    widget.player.addListener(_syncSpin);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appHidden = lifecycle != null && _isHiddenState(lifecycle);
    _syncSpin();
  }

  static bool _isHiddenState(AppLifecycleState state) =>
      state != AppLifecycleState.resumed && state != AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appHidden = _isHiddenState(state);
    _syncSpin();
  }

  @override
  void didUpdateWidget(covariant NeteaseMiniPlayerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_syncSpin);
      widget.player.addListener(_syncSpin);
      _syncSpin();
    }
  }

  void _syncSpin() {
    final shouldSpin =
        widget.player.currentSong != null &&
        widget.player.isPlaying &&
        !_appHidden;
    if (shouldSpin) {
      if (!_spinController.isAnimating) {
        _spinController.repeat();
      }
    } else if (_spinController.isAnimating) {
      _spinController.stop(canceled: false);
    }
  }

  @override
  void dispose() {
    widget.player.removeListener(_syncSpin);
    WidgetsBinding.instance.removeObserver(this);
    _spinController.dispose();
    super.dispose();
  }

  void _handleHorizontalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_dragDx < -42 || velocity < -420) {
      HapticFeedback.lightImpact();
      unawaited(widget.player.next());
    } else if (_dragDx > 42 || velocity > 420) {
      HapticFeedback.lightImpact();
      unawaited(widget.player.previous());
    }
    _dragDx = 0;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    final bottomInset = widget.includeBottomSafeArea
        ? MediaQuery.paddingOf(context).bottom
        : 0.0;

    return ExcludeSemantics(
      excluding: isDesktopPlatform,
      child: AnimatedBuilder(
        animation: widget.player,
        builder: (context, _) {
          final song = widget.player.currentSong;
          if (song == null) {
            return const SizedBox.shrink();
          }

          return DecoratedBox(
            decoration: BoxDecoration(
              color: palette.bgSurface,
              border: Border(
                top: BorderSide(
                  color: palette.borderHairline,
                  width: AppBorder.hairline,
                ),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) => _dragDx = 0,
                onHorizontalDragUpdate: (d) => _dragDx += d.delta.dx,
                onHorizontalDragEnd: _handleHorizontalDragEnd,
                onHorizontalDragCancel: () => _dragDx = 0,
                onTap: () => PlayerPageRoute.open(
                  context,
                  player: widget.player,
                  auth: widget.auth,
                ),
                child: SizedBox(
                  height: 56,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        // 经典迷你旋转黑胶圆盘
                        RepaintBoundary(
                          child: RotationTransition(
                            turns: _spinController,
                            child: _MiniVinylAvatar(
                              coverUrl: song.coverUrl,
                              outerColor: palette.vinylOuter,
                              grooveColor: palette.vinylGroove,
                            ),
                          ),
                        ),
                        const SizedBox(width: 11),
                        // 歌名 - 歌手（支持跑马灯与 WebDAV 角标）
                        Expanded(
                          child: _MiniTrackMeta(
                            song: song,
                            player: widget.player,
                            palette: palette,
                          ),
                        ),
                        const SizedBox(width: 6),
                        // 圆形进度环播放/暂停键
                        _MiniProgressPlayButton(
                          player: widget.player,
                          palette: palette,
                        ),
                        const SizedBox(width: 4),
                        // 播放队列按钮
                        IconButton(
                          tooltip: '播放队列',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 38,
                            height: 38,
                          ),
                          onPressed: () =>
                              showQueueSheet(context, widget.player),
                          icon: Icon(
                            Icons.queue_music_rounded,
                            color: palette.textPrimary,
                            size: 24,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MiniVinylAvatar extends StatelessWidget {
  const _MiniVinylAvatar({
    required this.coverUrl,
    required this.outerColor,
    required this.grooveColor,
  });

  final String? coverUrl;
  final Color outerColor;
  final Color grooveColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      padding: const EdgeInsets.all(6.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [grooveColor, outerColor, grooveColor, outerColor],
          stops: const [0.0, 0.58, 0.72, 1.0],
        ),
        border: Border.all(
          color: Colors.black.withValues(alpha: 0.14),
          width: 0.8,
        ),
      ),
      child: ClipOval(
        child: Artwork(url: coverUrl, size: 27, borderRadius: 14),
      ),
    );
  }
}

class _MiniTrackMeta extends StatelessWidget {
  const _MiniTrackMeta({
    required this.song,
    required this.player,
    required this.palette,
  });

  final Song song;
  final PlayerController player;
  final NeteasePalette palette;

  @override
  Widget build(BuildContext context) {
    bool isFallback = false;
    try {
      isFallback = player.isWebDavFallback;
    } catch (_) {}
    final isWebDav = isFallback || song.source == SongSource.webdav;
    final errorMsg = player.errorMessage;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: MarqueeText.text(
                song.title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
            ),
            if (isWebDav) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: palette.accent, width: 0.8),
                ),
                child: Text(
                  isFallback ? '云盘替补' : '云盘',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                    height: 1.15,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 1.5),
        Text(
          errorMsg ?? (player.isPreparing ? '正在缓冲加载…' : song.artist),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            color: errorMsg != null
                ? Theme.of(context).colorScheme.error
                : palette.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _MiniProgressPlayButton extends StatelessWidget {
  const _MiniProgressPlayButton({
    required this.player,
    required this.palette,
  });

  final PlayerController player;
  final NeteasePalette palette;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: player.isPreparing ? null : player.togglePlay,
      child: SizedBox(
        width: 34,
        height: 34,
        child: ValueListenableBuilder<Duration>(
          valueListenable: player.positionListenable,
          builder: (context, pos, _) {
            final totalMs = player.duration.inMilliseconds;
            final progress = totalMs > 0
                ? (pos.inMilliseconds / totalMs).clamp(0.0, 1.0)
                : 0.0;
            return CustomPaint(
              painter: _RingProgressPainter(
                progress: progress,
                trackColor: palette.borderHairline,
                progressColor: palette.accent,
              ),
              child: Center(
                child: Icon(
                  player.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 18,
                  color: palette.textPrimary,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _RingProgressPainter extends CustomPainter {
  const _RingProgressPainter({
    required this.progress,
    required this.trackColor,
    required this.progressColor,
  });

  final double progress;
  final Color trackColor;
  final Color progressColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - 2.4) / 2;
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0) {
      final activePaint = Paint()
        ..color = progressColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * progress,
        false,
        activePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingProgressPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.progressColor != progressColor;
  }
}
