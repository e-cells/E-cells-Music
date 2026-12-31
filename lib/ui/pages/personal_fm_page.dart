import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/download_controller.dart';
import '../../controllers/personal_fm_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../desktop/desktop_window_controls.dart';
import '../form_factor.dart';
import '../netease_theme_extension.dart';
import '../player/lyric_display_mode.dart';
import '../player/lyric_views.dart';
import '../player/netease_vinyl_disc.dart';
import '../player/player_backdrops.dart';
import '../player/player_comment_button.dart';
import '../player/player_controls.dart';
import '../player/poster_player.dart' show PosterLyricPreview;
import '../player/song_tap_handler.dart';
import '../widgets/audio_effects_sheet.dart';
import '../widgets/climax_slider_track.dart';
import '../widgets/desktop_anchored_menu.dart';
import '../widgets/marquee_text.dart';
import '../widgets/sleep_timer_sheet.dart';
import '../widgets/song_action_sheets.dart'
    show
        SongSheetAction,
        showAddToPlaylistSheet,
        showSongActionSheet,
        toggleLikeWithFeedback,
        watchMvWithFeedback;
import '../widgets/toast.dart';
import 'artist_detail_page.dart';

/// 网易云音乐经典沉浸式「私人漫游 FM」全屏电台页面。
///
/// 视觉与交互规范（与全局 [PlayerPage] 视觉体系一脉相承）：
/// - **沉浸动态模糊背景**：复用 [ArtworkBackground] 全屏封面高斯模糊与暗色渐变遮罩，支持下拉手势收起页面，移除底部叠床架屋的 `MiniPlayer`；
/// - **顶部三频道磨砂胶囊栏**：默认漫游 / 熟悉旋律 / 小众发现，切换频道即刻自动切歌起播，再次点击当前正在播放的频道可切下一首；
/// - **中央黑胶唱机 ⇄ 沉浸滚动歌词互切**：悬浮无框 [NeteaseVinylDisc] 配合实时歌词预览，点击唱片原地平滑翻转至全屏滚动歌词，左滑唱片快速切下一首；
/// - **网易云私人 FM 经典五键电台播控**：不感兴趣（心碎垃圾桶）/ 红心喜欢 / 播放暂停大圆钮 / 下一首漫游 / 刚听过历史（全程零待播列表剧透）。
class PersonalFmPage extends StatefulWidget {
  const PersonalFmPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.downloads,
    this.controller,
    this.autoPlayOnEnter = true,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final DownloadController downloads;

  /// 可选注入控制器（测试或外部复用）；未传时自动使用全局会话共享实例。
  final PersonalFmController? controller;

  /// 进入页面时若尚未播放漫游，是否自动起播当前频道（默认 `true`，对齐网易云原版私人 FM）。
  final bool autoPlayOnEnter;

  static Future<void> open(
    BuildContext context, {
    required MusicApi api,
    required AuthController auth,
    required PlayerController player,
    required DownloadController downloads,
    bool autoPlayOnEnter = true,
  }) {
    final page = PersonalFmPage(
      api: api,
      auth: auth,
      player: player,
      downloads: downloads,
      autoPlayOnEnter: autoPlayOnEnter,
    );
    if (isDesktopFormFactor) {
      // 整窗全屏：盖住标题栏/侧栏/底栏，与 PlayerPage 一致（页内自带
      // 窗口控制浮层）。推入根 Navigator——内层内容 Navigator 的话标题栏
      // 仍可见，会出现双份窗口按钮。路由类型可被 popPlayerRouteIfTop
      // 识别（桌面歌词「更多设置」打开时先退出本页）。
      return Navigator.of(context, rootNavigator: true).push(
        DesktopFmPageRoute<void>(builder: (_) => page),
      );
    }
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (_, _, _) => page,
        transitionsBuilder: (_, animation, _, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          );
        },
      ),
    );
  }

  @override
  State<PersonalFmPage> createState() => _PersonalFmPageState();
}

/// PC 桌面端私人 FM 整屏路由。
///
/// 与 [DesktopPlayerPageRoute]（player_route.dart）同构：渲染行为与
/// MaterialPageRoute 一致，仅增加可类型识别，供桌面 Shell 判断
/// 「根导航顶层是否为整屏页」（如桌面歌词「更多设置」要先退出本页）。
/// 不复用 DesktopPlayerPageRoute 是为了保留类型语义独立（播放页与
/// FM 页的退出策略可能分别演化）。
class DesktopFmPageRoute<T> extends MaterialPageRoute<T> {
  DesktopFmPageRoute({required super.builder});
}

class _PersonalFmPageState extends State<PersonalFmPage>
    with SingleTickerProviderStateMixin {
  late final PersonalFmController _fm;

  bool _showLyrics = false;
  double _dragDownY = 0.0;
  double _dragDistance = 0.0;
  bool _isDismissing = false;
  late final AnimationController _dismissController;
  late Animation<double> _dismissAnimation;
  double _coverSwipeDx = 0.0;

  @override
  void initState() {
    super.initState();
    _fm =
        widget.controller ??
        PersonalFmController.obtain(
          api: widget.api,
          player: widget.player,
          likedHashesProvider: _readLikedHashesSafe,
        );

    _dismissAnimation = const AlwaysStoppedAnimation(0.0);
    _dismissController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 240),
        )..addListener(() {
          setState(() {
            _dragDistance = _dismissAnimation.value;
          });
        });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_fm.ensureReady(autoPlay: widget.autoPlayOnEnter));
      }
    });
  }

  @override
  void dispose() {
    _dismissController.dispose();
    super.dispose();
  }

  Set<String> _readLikedHashesSafe() {
    try {
      return widget.auth.likedHashes;
    } catch (_) {
      return const <String>{};
    }
  }

  void _closePage() {
    Navigator.of(context).maybePop();
  }

  // ---------------- 下拉收起手势（对齐 PlayerPage） ----------------

  void _onVerticalDragDown(DragDownDetails details) {
    if (_isDismissing) return;
    _dragDownY = details.globalPosition.dy;
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (_isDismissing) return;
    if (_dismissController.isAnimating) {
      _dismissController.stop();
    }
    final slop = details.globalPosition.dy - _dragDownY;
    if (slop > 0) {
      setState(() => _dragDistance = slop);
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_isDismissing) return;
    final delta = details.primaryDelta ?? 0.0;
    final factor = _dragDistance > 80.0 ? 0.6 : 1.0;
    final next = math.max(0.0, _dragDistance + delta * factor);
    if (next != _dragDistance) {
      setState(() => _dragDistance = next);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_isDismissing) return;
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dragDistance > 80.0 || velocity > 800.0) {
      _isDismissing = true;
      _closePage();
    } else if (_dragDistance > 0) {
      _animateReset();
    }
  }

  void _onVerticalDragCancel() {
    if (!_isDismissing && _dragDistance > 0) {
      _animateReset();
    }
  }

  void _animateReset() {
    _isDismissing = false;
    _dismissAnimation = Tween<double>(begin: _dragDistance, end: 0.0).animate(
      CurvedAnimation(parent: _dismissController, curve: Curves.easeOutCubic),
    );
    _dismissController.forward(from: 0.0);
  }

  // ---------------- 频道与播控交互 ----------------

  Future<void> _handleModeSelect(PersonalFmMode targetMode) async {
    HapticFeedback.selectionClick();
    final isSameMode = targetMode == _fm.mode;
    if (!isSameMode) {
      Toast.info('已切换至「${targetMode.label}」');
    }
    // 用户主动点按频道标签：无论切换至新频道还是再次点按当前频道，均自动起播/切歌
    await _fm.selectChannel(targetMode, autoPlay: true);
  }

  Future<void> _handleTogglePlay() async {
    HapticFeedback.lightImpact();
    await _fm.togglePlay();
  }

  Future<void> _handleNextTrack() async {
    HapticFeedback.lightImpact();
    await _fm.nextTrackAction();
  }

  Future<void> _handleRefresh() async {
    if (_fm.isLoading) return;
    HapticFeedback.lightImpact();
    await _fm.refreshPool(autoPlay: true);
  }

  Future<void> _handleDislikeSong(Song? song) async {
    if (song == null) return;
    HapticFeedback.mediumImpact();
    final removed = await _fm.dislikeSong(song);
    if (removed != null && mounted) {
      Toast.info('已减少「${removed.title}」类似推荐');
    }
  }

  Future<void> _handleDownload(Song song) async {
    final quality = widget.player.audioQuality;
    await widget.downloads.download(song, quality);
    if (mounted) {
      Toast.success('已加入下载队列：${song.title}');
    }
  }

  void _openArtist(Song song) {
    final artist = song.artists.firstWhere(
      (a) => a.name.isNotEmpty,
      orElse: () => ArtistRef(id: '', name: song.artist),
    );
    if (artist.name.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          artist: artist,
          player: widget.player,
        ),
      ),
    );
  }

  void _showMoreActions(BuildContext anchorContext, Song? song) {
    if (song == null) {
      unawaited(_handleRefresh());
      return;
    }
    final downloaded = widget.downloads.isDownloaded(song);
    final canDownload =
        song.source != SongSource.local && song.source != SongSource.webdav;
    bool hasEffects = false;
    try {
      hasEffects = widget.player.isAudioEffectsSupported;
    } catch (_) {}

    showSongActionSheet(
      context: anchorContext,
      anchor: anchorBelow(anchorContext),
      song: song,
      actions: [
        SongSheetAction(
          icon: Icons.playlist_add_rounded,
          title: '收藏到歌单',
          onTap: () => showAddToPlaylistSheet(
            context: context,
            auth: widget.auth,
            song: song,
          ),
        ),
        if (canDownload)
          SongSheetAction(
            icon: downloaded
                ? Icons.download_done_rounded
                : Icons.download_rounded,
            title: downloaded ? '已下载' : '下载歌曲',
            onTap: downloaded ? () {} : () => _handleDownload(song),
          ),
        SongSheetAction(
          icon: Icons.ondemand_video_rounded,
          title: '观看 MV',
          onTap: () => watchMvWithFeedback(
            context: context,
            song: song,
            noMvMessage: '当前歌曲暂无 MV',
          ),
        ),
        SongSheetAction(
          icon: Icons.person_rounded,
          title: '查看歌手：${song.artist}',
          onTap: () => _openArtist(song),
        ),
        SongSheetAction(
          icon: hasEffects ? Icons.graphic_eq_rounded : Icons.bedtime_rounded,
          title: hasEffects ? '音效调节' : '睡眠定时',
          onTap: () {
            if (hasEffects) {
              showAudioEffectsSheet(context: context, player: widget.player);
            } else {
              showSleepTimerSheet(context: context, player: widget.player);
            }
          },
        ),
        SongSheetAction(
          icon: Icons.refresh_rounded,
          title: '重新调频换一批',
          onTap: _handleRefresh,
        ),
      ],
    );
  }

  void _showHistorySheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C20),
      builder: (sheetCtx) {
        return AnimatedBuilder(
          animation: Listenable.merge([_fm, widget.player]),
          builder: (context, _) {
            final history = _fm.history;
            final current = widget.player.currentSong;
            final accent = sheetCtx.ncPalette.accent;

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.62,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '刚听过的漫游曲目',
                                  style: TextStyle(
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '盲盒漫游不剧透待播列表 · 点击已播曲目可回放',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.52),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '${history.length} 首',
                              style: AppTextStyles.tabular(
                                TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white.withValues(alpha: 0.78),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                    if (history.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 48),
                        child: Text(
                          '漫游播放过的曲目会记录在这里',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.48),
                            fontSize: 13,
                          ),
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: history.length,
                          separatorBuilder: (_, _) => Divider(
                            height: 1,
                            indent: 20,
                            endIndent: 20,
                            color: Colors.white.withValues(alpha: 0.06),
                          ),
                          itemBuilder: (context, index) {
                            final item = history[index];
                            final isCurrent = isSameSong(current, item);
                            final itemFreq =
                                PersonalFmController.calcTrackFrequency(
                                  item,
                                  _fm.mode,
                                );
                            return ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 2,
                              ),
                              leading: Icon(
                                isCurrent
                                    ? Icons.equalizer_rounded
                                    : Icons.radio_rounded,
                                size: 19,
                                color: isCurrent
                                    ? accent
                                    : Colors.white.withValues(alpha: 0.46),
                              ),
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isCurrent ? accent : Colors.white,
                                ),
                              ),
                              subtitle: Text(
                                item.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white.withValues(alpha: 0.56),
                                ),
                              ),
                              trailing: Text(
                                'FM ${itemFreq.toStringAsFixed(1)}',
                                style: AppTextStyles.tabular(
                                  TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: isCurrent
                                        ? accent
                                        : Colors.white.withValues(alpha: 0.46),
                                  ),
                                ),
                              ),
                              onTap: () {
                                Navigator.of(sheetCtx).pop();
                                unawaited(_fm.replayHistory(item));
                              },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (size.height < 140 || size.width < 140) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.shrink(),
      );
    }

    Widget page = CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _closePage,
      },
      child: Focus(
        autofocus: true,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
          ),
          child: AnimatedBuilder(
            animation: Listenable.merge([
              _fm,
              widget.player,
              widget.auth,
              ThemeController.instance,
            ]),
            builder: (context, _) {
              final isChannelLoaded = _fm.isCurrentChannelLoaded;
              final isChannelPlaying = _fm.isCurrentChannelPlaying;
              final displayTrack = _fm.displayTrack;
              final freq = PersonalFmController.calcTrackFrequency(
                displayTrack,
                _fm.mode,
              );

              return Transform.translate(
                offset: Offset(0, _dragDistance),
                child: ClipRRect(
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(_dragDistance > 0 ? 14.0 : 0.0),
                  ),
                  child: Scaffold(
                    backgroundColor: const Color(0xFF121215),
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (displayTrack != null)
                          ArtworkBackground(
                            song: displayTrack,
                            playing: isChannelPlaying,
                            pageVisible: !_showLyrics,
                          )
                        else
                          const FallbackBackground(),
                        SafeArea(
                          child: Padding(
                            // 桌面端：本页以根 Navigator 整屏路由覆盖 shell，
                            // 标题栏不可见；顶部 36px 为页内窗口控制浮层
                            // （40px，半透明命中）留出视觉空间，避免胶囊栏
                            // 与三键重叠。
                            padding: EdgeInsets.only(
                              top: isDesktopFormFactor ? 36 : 0,
                            ),
                            child: Column(
                              children: [
                                _buildImmersionTopBar(
                                  context,
                                  displayTrack: displayTrack,
                                  freq: freq,
                                  isChannelPlaying: isChannelPlaying,
                                ),
                                Expanded(
                                  child: _buildMainContent(
                                    context,
                                    displayTrack: displayTrack,
                                    freq: freq,
                                    isChannelLoaded: isChannelLoaded,
                                    isChannelPlaying: isChannelPlaying,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    if (isDesktopFormFactor) {
      page = Stack(
        children: [
          page,
          const DesktopWindowControlsOverlay(iconColor: Colors.white),
        ],
      );
    }

    return ExcludeSemantics(excluding: isDesktopPlatform, child: page);
  }

  // ---------------- 顶部沉浸导航与网易云三频道磨砂胶囊 ----------------

  Widget _buildImmersionTopBar(
    BuildContext context, {
    required Song? displayTrack,
    required double freq,
    required bool isChannelPlaying,
  }) {
    final vinyl = ThemeController.instance.vinylCoverMode;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragDown: _onVerticalDragDown,
      onVerticalDragStart: _onVerticalDragStart,
      onVerticalDragUpdate: _onVerticalDragUpdate,
      onVerticalDragEnd: _onVerticalDragEnd,
      onVerticalDragCancel: _onVerticalDragCancel,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: '收起',
                  color: Colors.white,
                  onPressed: _closePage,
                  icon: const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 28,
                  ),
                ),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: _NeteaseFmChannelCapsule(
                        current: _fm.mode,
                        isPlaying: isChannelPlaying,
                        onSelect: _handleModeSelect,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: vinyl ? '切换方形封面' : '切换黑胶唱片',
                  color: Colors.white.withValues(alpha: 0.85),
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      ThemeController.instance.setVinylCoverMode(!vinyl),
                  icon: Icon(
                    vinyl
                        ? Icons.crop_square_rounded
                        : Icons.album_outlined,
                  ),
                ),
                Builder(
                  builder: (moreCtx) => IconButton(
                    tooltip: '更多操作',
                    color: Colors.white.withValues(alpha: 0.90),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showMoreActions(moreCtx, displayTrack),
                    icon: const Icon(Icons.more_horiz_rounded, size: 22),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_fm.isLoading) ...[
                  SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    _fm.isLoading && displayTrack == null
                        ? '正在调频寻觅「${_fm.mode.label}」曲目...'
                        : 'FM ${freq.toStringAsFixed(1)} MHz · ${_fm.mode.desc}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.tabular(
                      TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: Colors.white.withValues(alpha: 0.54),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- 主体舞台（自适应竖屏单栏 / 宽屏左右双栏） ----------------

  Widget _buildMainContent(
    BuildContext context, {
    required Song? displayTrack,
    required double freq,
    required bool isChannelLoaded,
    required bool isChannelPlaying,
  }) {
    if (_fm.isLoading && displayTrack == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '正在接入「${_fm.mode.label}」电波...',
              style: TextStyle(
                fontSize: 13.5,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      );
    }

    if (displayTrack == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.radio_rounded,
                size: 46,
                color: Colors.white.withValues(alpha: 0.48),
              ),
              const SizedBox(height: 12),
              Text(
                _fm.lastError ?? '当前频道暂无可用推荐',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: Colors.white.withValues(alpha: 0.76),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: _handleRefresh,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.16),
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重新调频'),
              ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWideSplit =
            constraints.maxWidth >= 680 ||
            (constraints.maxWidth > constraints.maxHeight &&
                constraints.maxHeight < 480);

        if (isWideSplit) {
          return _buildSplitStage(
            context,
            constraints: constraints,
            song: displayTrack,
            isChannelLoaded: isChannelLoaded,
            isChannelPlaying: isChannelPlaying,
          );
        }

        return _buildPortraitStage(
          context,
          constraints: constraints,
          song: displayTrack,
          isChannelLoaded: isChannelLoaded,
          isChannelPlaying: isChannelPlaying,
        );
      },
    );
  }

  Widget _buildPortraitStage(
    BuildContext context, {
    required BoxConstraints constraints,
    required Song song,
    required bool isChannelLoaded,
    required bool isChannelPlaying,
  }) {
    final compact = constraints.maxHeight < 620;
    final short = constraints.maxHeight < 500;
    final tiny = constraints.maxHeight < 380;
    final horizontalPadding = compact ? 20.0 : 28.0;
    final maxDiscByWidth = constraints.maxWidth - horizontalPadding * 2;
    final maxDiscByHeight =
        (constraints.maxHeight * (compact ? 0.36 : 0.43)).clamp(124.0, 286.0);
    final discSize = math.min(maxDiscByWidth * 0.88, maxDiscByHeight);
    final vinylMode = ThemeController.instance.vinylCoverMode;
    final songKey = song.hash.isNotEmpty ? song.hash : song.id;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragDown: _showLyrics ? null : _onVerticalDragDown,
      onVerticalDragStart: _showLyrics ? null : _onVerticalDragStart,
      onVerticalDragUpdate: _showLyrics ? null : _onVerticalDragUpdate,
      onVerticalDragEnd: _showLyrics ? null : _onVerticalDragEnd,
      onVerticalDragCancel: _showLyrics ? null : _onVerticalDragCancel,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          compact ? 4 : 8,
          horizontalPadding,
          compact ? 12 : 20,
        ),
        child: Column(
          children: [
            // 中央可翻转主舞台：黑胶唱机 ⇄ 沉浸滚动歌词
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: _showLyrics
                    ? _buildImmersionLyricsStage(
                        context,
                        song: song,
                        isChannelLoaded: isChannelLoaded,
                        allowTapToFlipBack: true,
                      )
                    : GestureDetector(
                        key: const ValueKey('fm_vinyl_stage'),
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragStart: (_) => _coverSwipeDx = 0.0,
                        onHorizontalDragUpdate: (d) =>
                            _coverSwipeDx += d.delta.dx,
                        onHorizontalDragEnd: (details) {
                          final velocity = details.primaryVelocity ?? 0.0;
                          if (_coverSwipeDx < -48 || velocity < -450) {
                            unawaited(_handleNextTrack());
                          }
                          _coverSwipeDx = 0.0;
                        },
                        onHorizontalDragCancel: () => _coverSwipeDx = 0.0,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Center(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: NeteaseVinylDisc(
                                    coverUrl: song.coverUrl,
                                    playing: isChannelPlaying,
                                    size: discSize,
                                    vinylMode: vinylMode,
                                    showTonearm: !short,
                                    songKey: songKey,
                                    onTap: () {
                                      HapticFeedback.lightImpact();
                                      if (!isChannelLoaded) {
                                        unawaited(_fm.startRoaming());
                                      } else {
                                        setState(() => _showLyrics = true);
                                      }
                                    },
                                    onLongPress: () =>
                                        _showMoreActions(context, song),
                                  ),
                                ),
                              ),
                            ),
                            if (!tiny) ...[
                              SizedBox(height: compact ? 8 : 14),
                              _buildLyricPreviewArea(
                                song: song,
                                isChannelLoaded: isChannelLoaded,
                                compact: compact,
                              ),
                            ],
                          ],
                        ),
                      ),
              ),
            ),
            SizedBox(height: compact ? 8 : 14),
            _buildSongMetaAndActionsRow(context, song: song),
            SizedBox(height: compact ? 8 : 14),
            _FmProgressBar(
              player: widget.player,
              song: song,
              isChannelLoaded: isChannelLoaded,
              compact: compact,
            ),
            SizedBox(height: compact ? 8 : 14),
            _buildNeteaseFmTransportBar(
              context,
              song: song,
              isChannelPlaying: isChannelPlaying,
              compact: short,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSplitStage(
    BuildContext context, {
    required BoxConstraints constraints,
    required Song song,
    required bool isChannelLoaded,
    required bool isChannelPlaying,
  }) {
    final compact = constraints.maxHeight < 400;
    final discSize = (constraints.maxHeight * (compact ? 0.56 : 0.62)).clamp(
      116.0,
      252.0,
    );
    final vinylMode = ThemeController.instance.vinylCoverMode;
    final songKey = song.hash.isNotEmpty ? song.hash : song.id;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 24 : 36,
        compact ? 4 : 12,
        compact ? 24 : 36,
        compact ? 10 : 18,
      ),
      child: Row(
        children: [
          Expanded(
            flex: 9,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: NeteaseVinylDisc(
                  coverUrl: song.coverUrl,
                  playing: isChannelPlaying,
                  size: discSize,
                  vinylMode: vinylMode,
                  showTonearm: discSize >= 148,
                  songKey: songKey,
                  onTap: () {
                    HapticFeedback.lightImpact();
                    if (!isChannelLoaded) {
                      unawaited(_fm.startRoaming());
                    } else if (!isChannelPlaying) {
                      // 分栏布局歌词已同屏展示，唱片无翻转语义；
                      // 已载入但暂停中时点唱片等同播放，与竖屏一致。
                      unawaited(_fm.togglePlay());
                    }
                  },
                  onLongPress: () => _showMoreActions(context, song),
                ),
              ),
            ),
          ),
          SizedBox(width: compact ? 20 : 36),
          Expanded(
            flex: 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSongMetaAndActionsRow(context, song: song),
                SizedBox(height: compact ? 6 : 12),
                Expanded(
                  child: _buildImmersionLyricsStage(
                    context,
                    song: song,
                    isChannelLoaded: isChannelLoaded,
                    allowTapToFlipBack: false,
                  ),
                ),
                SizedBox(height: compact ? 6 : 12),
                _FmProgressBar(
                  player: widget.player,
                  song: song,
                  isChannelLoaded: isChannelLoaded,
                  compact: compact,
                ),
                SizedBox(height: compact ? 6 : 12),
                _buildNeteaseFmTransportBar(
                  context,
                  song: song,
                  isChannelPlaying: isChannelPlaying,
                  compact: compact,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- 歌词预览与全屏歌词舞台 ----------------

  List<LyricLine> _readPlayerLyricsSafe(bool isChannelLoaded) {
    if (!isChannelLoaded) return const [];
    try {
      return widget.player.lyrics;
    } catch (_) {
      return const [];
    }
  }

  bool _canUsePosterLyricPreview(bool isChannelLoaded) {
    if (!isChannelLoaded) return false;
    try {
      // 探测 PlayerController 是否提供完整歌词预览字段（兼容测试轻量 Mock）
      final _ = widget.player.lyricPosition;
      final _ = widget.player.isScrubbing;
      final _ = widget.player.lyrics;
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _buildLyricPreviewArea({
    required Song song,
    required bool isChannelLoaded,
    required bool compact,
  }) {
    if (_canUsePosterLyricPreview(isChannelLoaded)) {
      return PosterLyricPreview(
        player: widget.player,
        compact: compact,
        isPageVisible: !_showLyrics,
        onLyricTap: () {
          HapticFeedback.lightImpact();
          setState(() => _showLyrics = true);
        },
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (!isChannelLoaded) {
          unawaited(_fm.startRoaming());
        } else {
          setState(() => _showLyrics = true);
        }
      },
      child: SizedBox(
        height: compact ? 44 : 56,
        child: Center(
          child: Text(
            isChannelLoaded
                ? '点击唱片切换沉浸歌词 · 左滑切下一首'
                : '${_fm.mode.desc} · 点击播放开启漫游',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: compact ? 12.5 : 13.5,
              fontWeight: FontWeight.w500,
              color: Colors.white.withValues(alpha: 0.62),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImmersionLyricsStage(
    BuildContext context, {
    required Song song,
    required bool isChannelLoaded,
    required bool allowTapToFlipBack,
  }) {
    final lyrics = _readPlayerLyricsSafe(isChannelLoaded);
    int activeIdx = -1;
    if (lyrics.isNotEmpty) {
      try {
        activeIdx = widget.player.activeLyricIndex;
      } catch (_) {
        activeIdx = 0;
      }
    }

    Widget stageContent;
    if (!isChannelLoaded) {
      stageContent = Center(
        child: Text(
          '点击下方播放键即可开始「${_fm.mode.label}」并同步滚动歌词',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            color: Colors.white.withValues(alpha: 0.62),
          ),
        ),
      );
    } else if (lyrics.isEmpty) {
      stageContent = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.player.isPreparing ? '正在加载歌词...' : '纯音乐或暂无歌词',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.white.withValues(alpha: 0.76),
              ),
            ),
            if (!widget.player.isPreparing) ...[
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () {
                  try {
                    unawaited(widget.player.ensureLyricsLoaded());
                  } catch (_) {}
                },
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white.withValues(alpha: 0.78),
                ),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重新获取歌词', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ],
        ),
      );
    } else {
      stageContent = LyricViewport(
        player: widget.player,
        songHash: song.hash,
        lyrics: lyrics,
        activeIndex: activeIdx,
        isPreparing: widget.player.isPreparing,
        displayMode: LyricDisplayMode.lyricsWithTranslation,
        isPageVisible: true,
        lyricScale: 1.0,
      );
    }

    if (!allowTapToFlipBack) {
      return KeyedSubtree(
        key: const ValueKey('fm_lyrics_split'),
        child: stageContent,
      );
    }

    return GestureDetector(
      key: const ValueKey('fm_lyrics_stage'),
      behavior: HitTestBehavior.translucent,
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _showLyrics = false);
      },
      child: Stack(
        children: [
          Positioned.fill(child: stageContent),
          Positioned(
            top: 0,
            right: 0,
            child: Tooltip(
              message: '返回黑胶唱片',
              child: Material(
                color: Colors.white.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => setState(() => _showLyrics = false),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.album_rounded,
                          size: 13,
                          color: Colors.white.withValues(alpha: 0.78),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '唱片',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.white.withValues(alpha: 0.82),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- 歌曲信息行与网易云私人 FM 五键专属播控 ----------------

  Widget _buildSongMetaAndActionsRow(
    BuildContext context, {
    required Song song,
  }) {
    final album = song.albumName?.trim() ?? '';
    final subtitle = album.isNotEmpty ? '${song.artist} · $album' : song.artist;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              MarqueeText.text(
                song.title,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openArtist(song),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: 0.68),
                              ),
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 15,
                            color: Colors.white.withValues(alpha: 0.54),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PlayerAudioQualityPill(player: widget.player, compact: true),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: '收藏到歌单',
          iconSize: 22,
          visualDensity: VisualDensity.compact,
          color: Colors.white.withValues(alpha: 0.84),
          onPressed: () => showAddToPlaylistSheet(
            context: context,
            auth: widget.auth,
            song: song,
          ),
          icon: const Icon(Icons.playlist_add_rounded),
        ),
        PlayerCommentButton(
          player: widget.player,
          song: song,
          iconSize: 21,
          iconColor: Colors.white.withValues(alpha: 0.86),
        ),
      ],
    );
  }

  Widget _buildNeteaseFmTransportBar(
    BuildContext context, {
    required Song song,
    required bool isChannelPlaying,
    required bool compact,
  }) {
    final liked = widget.auth.isLiked(song);
    final isBuffering = widget.player.isPreparing;
    final historyCount = _fm.history.length;

    final sideBtnSize = compact ? 42.0 : 46.0;
    final sideIconSize = compact ? 23.0 : 26.0;
    final mainBtnSize = compact ? 58.0 : 66.0;
    final mainIconSize = compact ? 32.0 : 36.0;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        // 1. 不感兴趣（网易云私人 FM 经典心碎/垃圾桶切歌键）
        SizedBox.square(
          dimension: sideBtnSize,
          child: IconButton(
            tooltip: '不感兴趣',
            padding: EdgeInsets.zero,
            iconSize: sideIconSize,
            color: Colors.white.withValues(alpha: 0.82),
            onPressed: () => unawaited(_handleDislikeSong(song)),
            icon: const Icon(Icons.heart_broken_outlined),
          ),
        ),

        // 2. 红心喜欢
        SizedBox.square(
          dimension: sideBtnSize,
          child: IconButton(
            tooltip: liked ? '取消喜欢' : '喜欢',
            padding: EdgeInsets.zero,
            iconSize: sideIconSize + 2,
            onPressed: () => toggleLikeWithFeedback(widget.auth, song),
            icon: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: liked
                  ? const Color(0xFFEC4141)
                  : Colors.white.withValues(alpha: 0.86),
            ),
          ),
        ),

        // 3. 中央主播放 / 暂停高光圆钮
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          // 加载中忽略点按：起播在途（isPreparing）时 isPlaying 仍为 false，
          // 再 togglePlay 会与在途起播竞争——PC 端表现为「点了没反应」
          // 或「刚出声就被暂停」。
          onTap: isBuffering ? null : _handleTogglePlay,
          child: Tooltip(
            message: isBuffering
                ? '正在加载'
                : (isChannelPlaying ? '暂停' : '开始漫游'),
            child: Container(
              width: mainBtnSize,
              height: mainBtnSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.22),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              alignment: Alignment.center,
              child: isBuffering
                  ? SizedBox(
                      width: mainIconSize * 0.68,
                      height: mainIconSize * 0.68,
                      child: const CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Color(0xFF161618),
                      ),
                    )
                  : Icon(
                      isChannelPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: mainIconSize,
                      color: const Color(0xFF161618),
                    ),
            ),
          ),
        ),

        // 4. 下一首漫游曲目
        SizedBox.square(
          dimension: sideBtnSize,
          child: IconButton(
            tooltip: '下一首',
            padding: EdgeInsets.zero,
            iconSize: sideIconSize + 7,
            color: Colors.white.withValues(alpha: 0.92),
            onPressed: _handleNextTrack,
            icon: const Icon(Icons.skip_next_rounded),
          ),
        ),

        // 5. 刚听过（仅回看本次会话已播记录，零待播剧透）
        SizedBox.square(
          dimension: sideBtnSize,
          child: IconButton(
            tooltip: '刚听过',
            padding: EdgeInsets.zero,
            iconSize: sideIconSize,
            color: Colors.white.withValues(alpha: 0.82),
            onPressed: _showHistorySheet,
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(Icons.history_rounded),
                if (historyCount > 0)
                  Positioned(
                    right: -6,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3.5,
                        vertical: 0.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        historyCount > 99 ? '99+' : '$historyCount',
                        style: AppTextStyles.tabular(
                          const TextStyle(
                            fontSize: 8.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                            height: 1.15,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 网易云私人漫游顶栏半透明磨砂三频道胶囊切换器。
class _NeteaseFmChannelCapsule extends StatelessWidget {
  const _NeteaseFmChannelCapsule({
    required this.current,
    required this.isPlaying,
    required this.onSelect,
  });

  final PersonalFmMode current;
  final bool isPlaying;
  final ValueChanged<PersonalFmMode> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.14),
          width: AppBorder.hairline,
        ),
      ),
      child: Row(
        children: [
          for (final mode in PersonalFmMode.values)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onSelect(mode),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: current == mode
                        ? Colors.white.withValues(alpha: 0.22)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (current == mode && isPlaying) ...[
                        Container(
                          width: 5,
                          height: 5,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(0xFFEC4141),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      Flexible(
                        child: Text(
                          mode.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: current == mode
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: current == mode
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 私人漫游专属沉浸进度条：
/// - 本频道已载入全局播放器时实时跟随播放进度、支持拖拽 Seek 与高潮点标记；
/// - 待机未载入时展示静态 `00:00 / 曲目时长`，避免串显上一首普通歌单的播放位置。
class _FmProgressBar extends StatefulWidget {
  const _FmProgressBar({
    required this.player,
    required this.song,
    required this.isChannelLoaded,
    this.compact = false,
  });

  final PlayerController player;
  final Song song;
  final bool isChannelLoaded;
  final bool compact;

  @override
  State<_FmProgressBar> createState() => _FmProgressBarState();
}

class _FmProgressBarState extends State<_FmProgressBar> {
  double? _dragValue;

  Duration _readPositionSafe() {
    if (!widget.isChannelLoaded) return Duration.zero;
    try {
      return widget.player.smoothPosition;
    } catch (_) {
      return widget.player.positionListenable.value;
    }
  }

  Duration _readDurationSafe() {
    if (widget.isChannelLoaded && widget.player.duration > Duration.zero) {
      return widget.player.duration;
    }
    return widget.song.duration ?? Duration.zero;
  }

  double? _readClimaxStartSafe(int durationMs) {
    if (!widget.isChannelLoaded || durationMs <= 0) return null;
    try {
      final climax = widget.player.climax;
      if (climax != null && climax.isValid) {
        final ratio = (climax.startTime.inMilliseconds / durationMs).clamp(
          0.0,
          1.0,
        );
        if (ratio > 0 && ratio < 1.0) return ratio;
      }
    } catch (_) {}
    return null;
  }

  static String _fmt(Duration d) {
    final totalSec = math.max(0, d.inSeconds);
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final textColor = Colors.white.withValues(alpha: 0.62);

    return ValueListenableBuilder<Duration>(
      valueListenable: widget.player.positionListenable,
      builder: (context, _, _) {
        final total = _readDurationSafe();
        final durationMs = total.inMilliseconds;
        final max = durationMs <= 0 ? 1.0 : durationMs.toDouble();
        final pos = _readPositionSafe();
        final value = (_dragValue ?? pos.inMilliseconds)
            .clamp(0, max.toInt())
            .toDouble();
        final shownPos = _dragValue != null
            ? Duration(milliseconds: _dragValue!.round())
            : pos;
        final climaxStart = _readClimaxStartSafe(durationMs);

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: widget.compact ? 2.4 : 3.0,
                thumbShape: RoundSliderThumbShape(
                  enabledThumbRadius: widget.compact ? 4.2 : 5.2,
                  disabledThumbRadius: widget.compact ? 3.5 : 4.2,
                ),
                overlayShape: RoundSliderOverlayShape(
                  overlayRadius: widget.compact ? 10 : 13,
                ),
                activeTrackColor: Colors.white.withValues(alpha: 0.92),
                inactiveTrackColor: Colors.white.withValues(alpha: 0.20),
                disabledActiveTrackColor: Colors.white.withValues(alpha: 0.45),
                disabledInactiveTrackColor: Colors.white.withValues(
                  alpha: 0.16,
                ),
                thumbColor: Colors.white,
                disabledThumbColor: Colors.white.withValues(alpha: 0.55),
                trackShape: ClimaxSliderTrackShape(
                  climaxStart: climaxStart,
                  markerColor: Colors.white.withValues(alpha: 0.55),
                ),
              ),
              child: Slider(
                value: value,
                max: max,
                onChanged: widget.isChannelLoaded && durationMs > 0
                    ? (v) => setState(() => _dragValue = v)
                    : null,
                onChangeEnd: widget.isChannelLoaded && durationMs > 0
                    ? (v) async {
                        try {
                          await widget.player.seek(
                            Duration(milliseconds: v.round()),
                          );
                        } catch (_) {
                          Toast.error('定位失败，请重试');
                        }
                        if (mounted) {
                          setState(() => _dragValue = null);
                        }
                      }
                    : null,
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.compact ? 2 : 4),
              child: Row(
                children: [
                  Text(
                    _fmt(shownPos),
                    style: AppTextStyles.tabular(
                      TextStyle(
                        color: textColor,
                        fontSize: widget.compact ? 11 : 11.5,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _fmt(total),
                    style: AppTextStyles.tabular(
                      TextStyle(
                        color: textColor,
                        fontSize: widget.compact ? 11 : 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
