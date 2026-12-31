import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/mv_player_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../models/music_models.dart';
import '../../services/identify_service.dart';
import '../../services/music_api.dart';
import '../../services/network_monitor.dart';
import '../../services/search_history_service.dart';
import '../widgets/artwork.dart';
import '../widgets/app_search_field.dart';
import '../widgets/app_song_row.dart';
import '../widgets/horizontal_wheel_scroll.dart';
import '../widgets/mini_player.dart';
import '../widgets/mv_card.dart';
import '../widgets/song_action_sheets.dart' show toggleLikeWithFeedback;
import '../widgets/toast.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../keyboard_focus_guard.dart';
import '../netease_theme_extension.dart';
import '../player/song_tap_handler.dart';
import 'artist_detail_page.dart';
import 'identify_page.dart';
import 'webdav_settings_page.dart';
import 'mv_player_page.dart';
import 'playlist_detail_page.dart';
import 'dart:math' as math;
import '../form_factor.dart';
import 'search_song_results.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.initialQuery,
    this.embedded = false,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 进入后立即搜索的关键词（桌面顶栏提交 / 移动端深链）。
  final String? initialQuery;

  /// 桌面内容区嵌入模式：顶栏已持有搜索框，本页不再展示页内搜索条
  /// 与取消按钮，只保留结果与类型切换。
  final bool embedded;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

/// 搜索平台。
enum _SearchPlatform { kugou, netease, webdav }

/// 酷狗搜索类型。
enum _SearchType { song, artist, album, playlist, mv }

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  Timer? _debounce;
  StreamSubscription<void>? _hotReloadSub;

  List<SearchHotCategory> _hotCategories = const [];
  var _hotLoading = true;
  var _hotFailed = false;
  List<String> _suggestions = const [];
  List<Song> _results = const [];
  List<SearchArtistResult> _artistResults = const [];
  List<SearchAlbumResult> _albumResults = const [];
  List<SearchPlaylistResult> _playlistResults = const [];
  List<MvInfo> _mvResults = const [];
  bool _loading = false;
  bool _searched = false;
  // 搜索失败标记：区分"真无结果"与"网络失败"，失败时展示重试入口。
  String? _searchError;
  // 搜索代际守卫：提交/点热门词/切平台/切类型都能并发触发 _search，
  // 慢的旧响应若不识别代际会覆盖新结果（输入框已是 B、列表却是 A 的）。
  int _searchSeq = 0;
  // 上次输入框文本是否为空：清除按钮/右内边距只依赖"有无文字"，
  // 仅在跨越空/非空边界时才需要整页 setState（见 _onTextChanged）。
  bool _lastTextWasEmpty = true;
  // 输入框焦点态：外层白卡边框据此染 primary，内层强制无边框，
  // 避免主题 focusedBorder 蓝圈和外卡叠成双边框。
  bool _searchFocused = false;
  _SearchPlatform _platform = _SearchPlatform.kugou;
  _SearchType _searchType = _SearchType.song;
  bool _batchMode = false;
  final Set<String> _selectedSongKeys = <String>{};

  // 搜索历史
  final _historyService = SearchHistoryService();
  List<String> _searchHistory = const [];
  bool _historyExpanded = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChanged);
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) {
      _controller.text = initial;
      _lastTextWasEmpty = false;
    }
    // 嵌入模式由顶栏负责聚焦与浮层；独立页仍自动聚焦。
    if (!widget.embedded) {
      _focusNode.requestFocus();
    }
    _loadHotKeywords();
    _loadSearchHistory();
    _controller.addListener(_onTextChanged);
    // 热搜加载失败停留空白时，网络恢复后自动重载。
    _hotReloadSub = NetworkMonitor.instance.onConnectivityRestored.listen((_) {
      if (mounted && _hotFailed) _loadHotKeywords();
    });
    if (initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search(initial);
      });
    }
  }

  void _handleFocusChanged() {
    if (!mounted) return;
    final focused = _focusNode.hasFocus;
    if (focused != _searchFocused) {
      setState(() => _searchFocused = focused);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _hotReloadSub?.cancel();
    _focusNode.removeListener(_handleFocusChanged);
    _controller.dispose();
    _focusNode.dispose();
    _results = const [];
    _artistResults = const [];
    _albumResults = const [];
    _playlistResults = const [];
    _mvResults = const [];
    _suggestions = const [];
    _hotCategories = const [];
    _searchHistory = const [];
    super.dispose();
  }

  Future<void> _loadHotKeywords() async {
    setState(() {
      _hotLoading = true;
      _hotFailed = false;
    });
    try {
      final categories = await widget.api.searchHotKeywords();
      if (mounted) {
        setState(() {
          _hotCategories = categories;
          _hotLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _hotLoading = false;
          _hotFailed = true;
        });
      }
    }
  }

  /// 加载本地搜索历史。
  Future<void> _loadSearchHistory() async {
    // initState/onDelete 处为 fire-and-forget 调用，失败不得外溢成未捕获异常。
    try {
      final history = await _historyService.getHistory();
      if (mounted) setState(() => _searchHistory = history);
    } catch (error) {
      debugPrint('[search] 搜索历史加载失败（忽略）: $error');
    }
  }

  void _onTextChanged() {
    _debounce?.cancel();
    final text = _controller.text.trim();
    // 只在 UI 依赖文本状态的时刻重建整页：跨越空/非空边界（清除按钮、
    // 无文字时的右内边距显隐）或残留搜索错误需要清除时。连续输入
    // （非空→非空）不重建，避免每个按键重排热搜/结果区；建议词由
    // 防抖后的 _fetchSuggestions 自行 setState 刷新。
    final crossedEmptyBoundary = text.isEmpty != _lastTextWasEmpty;
    _lastTextWasEmpty = text.isEmpty;
    if (crossedEmptyBoundary || _searchError != null) {
      setState(() {
        // 文本变化后旧搜索错误不再适用，清除以免对未搜过的词展示"搜索失败"。
        _searchError = null;
        if (text.isEmpty) {
          _suggestions = const [];
          _results = const [];
          _searched = false;
        }
      });
    }
    if (text.isEmpty) return;
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _fetchSuggestions(text);
    });
  }

  Future<void> _fetchSuggestions(String keywords) async {
    if (_platform == _SearchPlatform.webdav) {
      final webDav = widget.player.webDavController;
      final hits = webDav?.searchSongs(keywords) ?? const <Song>[];
      final suggestions =
          hits.take(8).map((s) => '${s.title} - ${s.artist}').toList();
      if (mounted && _controller.text.trim() == keywords) {
        setState(() => _suggestions = suggestions);
      }
      return;
    }
    try {
      final suggestions = await widget.api.searchSuggest(keywords);
      if (mounted && _controller.text.trim() == keywords) {
        setState(() => _suggestions = suggestions);
      }
    } catch (_) {}
  }

  Future<void> _search(String keywords) async {
    if (keywords.isEmpty) return;
    // 收键盘放在 _search 本体，而不是只放在 _onSubmit：点热搜词
    // （_onKeywordTap）、切平台（_switchPlatform）、切搜索类型
    // （_switchSearchType）与 initialQuery 自动搜都直接调这里，否则这些
    // 路径下键盘不收起、挡住结果列表。
    _focusNode.unfocus();
    _debounce?.cancel();
    final seq = ++_searchSeq;
    setState(() {
      _loading = true;
      _suggestions = const [];
      _searched = true;
      _searchError = null;
      _batchMode = false;
      _selectedSongKeys.clear();
    });
    var searchSucceeded = false;
    try {
      if (_platform == _SearchPlatform.netease) {
        if (_searchType == _SearchType.mv) {
          final mvs = await widget.api.searchNetEaseMvs(keywords);
          if (mounted && seq == _searchSeq) setState(() => _mvResults = mvs);
        } else {
          final songs = await widget.api.searchNetEaseSongs(keywords);
          if (mounted && seq == _searchSeq) setState(() => _results = songs);
        }
      } else if (_platform == _SearchPlatform.webdav) {
        final webDav = widget.player.webDavController;
        final songs = webDav?.searchSongs(keywords) ?? const <Song>[];
        if (mounted && seq == _searchSeq) setState(() => _results = songs);
      } else {
        switch (_searchType) {
          case _SearchType.song:
            final songs = await widget.api.searchSongs(keywords);
            if (mounted && seq == _searchSeq) setState(() => _results = songs);
          case _SearchType.artist:
            final artists = await widget.api.searchArtists(keywords);
            if (mounted && seq == _searchSeq) {
              setState(() => _artistResults = artists);
            }
          case _SearchType.album:
            final albums = await widget.api.searchAlbums(keywords);
            if (mounted && seq == _searchSeq) {
              setState(() => _albumResults = albums);
            }
          case _SearchType.playlist:
            final playlists = await widget.api.searchPlaylists(keywords);
            if (mounted && seq == _searchSeq) {
              setState(() => _playlistResults = playlists);
            }
          case _SearchType.mv:
            final mvs = await widget.api.searchMvs(keywords);
            if (mounted && seq == _searchSeq) {
              setState(() => _mvResults = mvs);
            }
        }
      }
      // 已被更新的搜索取代：不落结果、不记历史、不动 loading
      //（loading 由最新一次搜索的 finally 收口）。
      if (seq != _searchSeq) return;
      searchSucceeded = true;
    } catch (error) {
      debugPrint('[search] 搜索失败: $error');
      if (mounted && seq == _searchSeq) {
        setState(() {
          _results = const [];
          _artistResults = const [];
          _albumResults = const [];
          _playlistResults = const [];
          _mvResults = const [];
          _searchError = error.toString();
        });
      }
    } finally {
      if (mounted && seq == _searchSeq) setState(() => _loading = false);
    }
    // 历史记录与结果展示解耦：写入失败（磁盘满/通道故障）不得把已成功
    // 展示的搜索结果清成"无结果"。
    if (!searchSucceeded || !mounted) return;
    try {
      await _historyService.add(keywords);
      await _loadSearchHistory();
    } catch (error) {
      debugPrint('[search] 搜索历史写入失败（忽略）: $error');
    }
  }

  void _onSubmit() {
    final text = _controller.text.trim();
    if (text.isNotEmpty) {
      _focusNode.unfocus();
      _search(text);
    }
  }

  /// 键盘提交（Enter）入口：IME 组词期间忽略提交。
  ///
  /// 组词中的 Enter 是"选词"而非"确认"，照常提交会误发搜索
  /// （见 keyboard_focus_guard.dart 的 IME 守卫；纯防御，触屏无风险）。
  void _onSubmitFromKeyboard() {
    if (isImeComposingActive(_controller.value)) return;
    _onSubmit();
  }

  void _onKeywordTap(String keyword) {
    _controller.text = keyword;
    _controller.selection = TextSelection.fromPosition(
      TextPosition(offset: keyword.length),
    );
    _search(keyword);
  }

  void _switchPlatform(_SearchPlatform platform) {
    if (_platform == platform) return;
    setState(() {
      _platform = platform;
      _batchMode = false;
      _selectedSongKeys.clear();
      if (platform == _SearchPlatform.netease &&
          _searchType != _SearchType.song &&
          _searchType != _SearchType.mv) {
        _searchType = _SearchType.song;
      }
    });
    // 如果已有搜索关键词，切换平台后自动重新搜索
    final text = _controller.text.trim();
    if (text.isNotEmpty && _searched) {
      _search(text);
    }
  }

  void _switchSearchType(_SearchType type) {
    if (_searchType == type) return;
    setState(() {
      _searchType = type;
      _batchMode = false;
      _selectedSongKeys.clear();
    });
    final text = _controller.text.trim();
    if (text.isNotEmpty && _searched) {
      _search(text);
    }
  }

  void _toggleSelectSong(Song song) {
    final key = SearchSongResults.songSelectKey(song);
    setState(() {
      if (!_selectedSongKeys.add(key)) {
        _selectedSongKeys.remove(key);
      }
    });
  }

  void _toggleSelectAllSongs() {
    final allKeys = _results.map(SearchSongResults.songSelectKey).toSet();
    final allSelected =
        allKeys.isNotEmpty && allKeys.every(_selectedSongKeys.contains);
    setState(() {
      _selectedSongKeys.clear();
      if (!allSelected) {
        _selectedSongKeys.addAll(allKeys);
      }
    });
  }

  List<Song> get _selectedSongs => _results
      .where((s) => _selectedSongKeys.contains(SearchSongResults.songSelectKey(s)))
      .toList();

  Future<void> _batchDownloadSelected() async {
    final targets = _selectedSongs;
    if (targets.isEmpty) return;
    final downloads = widget.player.downloadController;
    if (downloads == null) {
      Toast.info('下载管理器未就绪');
      return;
    }
    await downloads.enqueueBatch(targets, widget.player.audioQuality);
    if (!mounted) return;
    Toast.success('已将 ${targets.length} 首歌曲加入下载队列');
    setState(() {
      _batchMode = false;
      _selectedSongKeys.clear();
    });
  }

  void _playSong(Song song) {
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: song,
    )) {
      return;
    }
    widget.player.playSong(song, queue: _results);
  }

  /// 播放 MV：结果集作为队列，随播随切（与歌曲搜索点播同构）。
  void _playMv(MvInfo mv) {
    final mvPlayer = MvPlayerController.instance;
    if (MvInfo.isSameMv(mvPlayer.currentMv, mv) && mvPlayer.hasActiveSession) {
      if (!mvPlayer.isPlaying && !mvPlayer.isPreparing) {
        unawaited(mvPlayer.togglePlay());
      }
      unawaited(MvPlayerPage.open(context, mvPlayer: mvPlayer));
      return;
    }
    unawaited(mvPlayer.playMv(mv, queue: _mvResults));
    unawaited(MvPlayerPage.open(context, mvPlayer: mvPlayer));
  }

  /// 打开听歌识曲页：PC 桌面嵌入与车机横屏推入内容区 Navigator（保留
  /// 常驻播放面板/侧边栏），手机竖屏走全屏路由。
  /// 调用点已用 [IdentifyService.isSupported] 把关,不支持平台按钮不渲染。
  /// 入口防抖见 [IdentifyService.tryConsumeEntry]:双击会推出两页抢采集。
  void _openIdentify(BuildContext context) {
    if (!IdentifyService.tryConsumeEntry()) return;
    // 车机横屏与桌面嵌入一样只占内容区：识曲页推入内层 Navigator，
    // 左侧 CarLeftPlayerPanel 常驻可见可操作（推根 Navigator 会盖住它）。
    final size = MediaQuery.sizeOf(context);
    final isCarLandscape =
        size.width > size.height && ThemeController.instance.carModeEnabled;
    final inContentArea = widget.embedded || isCarLandscape;
    Navigator.of(context, rootNavigator: !inContentArea).push(
      MaterialPageRoute<void>(
        fullscreenDialog: !inContentArea,
        builder: (_) => IdentifyPage(
          player: widget.player,
          auth: widget.auth,
          musicApi: widget.api,
        ),
      ),
    );
  }

  void _openArtist(Song song) {
    if (song.source != SongSource.kugou) {
      Toast.info('其他平台歌曲暂不支持查看歌手');
      return;
    }
    final artist = song.artists.firstWhere(
      (a) => a.name.isNotEmpty,
      orElse: () => const ArtistRef(id: '', name: ''),
    );
    if (artist.name.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          artist: artist,
          player: widget.player,
        ),
      ),
    );
  }

  Widget _buildCarSearchHeader(BuildContext context, ColorScheme colorScheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      children: [
        IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.arrow_back_ios_new_rounded),
        ),
        const SizedBox(width: 12),
        // 识曲入口对齐移动端搜索页：搜索胶囊左侧的裸图标按钮（isSupported
        // 闸门：不支持平台不渲染）。与胶囊紧邻表达归属，同时和右侧
        // 「搜索」主按钮拉开距离，避免想点搜索时误触识曲。
        if (IdentifyService.isSupported) ...[
          IconButton(
            tooltip: '听歌识曲',
            icon: Icon(
              Icons.graphic_eq_rounded,
              color: colorScheme.primary,
            ),
            onPressed: () => _openIdentify(context),
          ),
          const SizedBox(width: 2),
        ],
        Expanded(
          child: Container(
            height: 46,
            decoration: BoxDecoration(
              color: isDark
                  ? colorScheme.surfaceContainerHighest
                  : colorScheme.surfaceContainerHighest.withValues(alpha: .54),
              borderRadius: BorderRadius.circular(23),
              border: Border.all(
                color: _searchFocused
                    ? colorScheme.primary.withValues(alpha: .65)
                    : isDark
                        ? colorScheme.outlineVariant.withValues(alpha: .85)
                        : colorScheme.outlineVariant.withValues(alpha: .45),
                width: _searchFocused ? 1.3 : 1,
              ),
            ),
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _onSubmitFromKeyboard(),
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: isDark
                        ? colorScheme.onSurface.withValues(alpha: .92)
                        : null,
                  ),
              decoration: InputDecoration(
                filled: false,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: isDark
                      ? colorScheme.onSurface.withValues(alpha: .92)
                      : colorScheme.onSurfaceVariant,
                ),
                suffixIcon: _controller.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          color: isDark
                              ? colorScheme.onSurface.withValues(alpha: .86)
                              : null,
                        ),
                        onPressed: () {
                          _controller.clear();
                          _focusNode.requestFocus();
                        },
                      )
                    : null,
                hintText: '搜索歌曲，歌手，歌单',
                hintStyle: TextStyle(
                  color: isDark
                      ? colorScheme.onSurface.withValues(alpha: .62)
                      : colorScheme.onSurfaceVariant,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        // 与左侧胶囊等高（46）的 tonal 药丸按钮：无阴影、与搜索框对齐；
        // 深色字落在浅色容器上，换任何种子色（尤其浅色金）对比度都不翻车。
        SizedBox(
          height: 46,
          child: FilledButton.tonal(
            onPressed: _onSubmit,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(23),
              ),
            ),
            child: const Text(
              '搜索',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width > size.height;
    final colorScheme = Theme.of(context).colorScheme;
    // 车机式搜索栏仅在车机模式开启时使用，普通横屏用标准布局。
    final isCarMode = isLandscape && ThemeController.instance.carModeEnabled;

    if (isCarMode) {
      return Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
            child: Column(
              children: [
                _buildCarSearchHeader(context, colorScheme),
                const SizedBox(height: 16),
                Expanded(
                  child: AnimatedBuilder(
                    animation: widget.auth,
                    builder: (context, _) => _buildBody(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 桌面嵌入模式：顶栏搜索框负责输入，本页只展示返回、关键词与结果。
    if (widget.embedded) {
      final query = _controller.text.trim();
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: AdaptiveContentPadding(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    ),
                    Expanded(
                      child: Text(
                        query.isEmpty ? '搜索' : '搜索“$query”',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: AnimatedBuilder(
                  animation: widget.auth,
                  builder: (context, _) => _buildBody(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        toolbarHeight: 56,
        titleSpacing: 4,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        // 搜索胶囊统一样式唯一来源：见 AppSearchField（与首页同高 36、
        // 同圆角、同底色、同搜索图标与同提示样式，聚焦主色细边框由组件
        // 内部自管，页内不再重复写 Container + TextField）。
        // 胶囊左侧是识曲入口（isSupported 闸门：不支持平台不渲染，
        // 行内只剩胶囊本身，维持原布局）。
        title: Row(
          children: [
            if (IdentifyService.isSupported) ...[
              IconButton(
                // 高度对齐 36 胶囊行：收紧约束与内边距，按钮不撑高标题行。
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                iconSize: 20,
                tooltip: '听歌识曲',
                icon: const Icon(Icons.graphic_eq_rounded),
                onPressed: () => _openIdentify(context),
              ),
              const SizedBox(width: 2),
            ],
            Expanded(
              child: AppSearchField(
                controller: _controller,
                focusNode: _focusNode,
                hintText: '搜索歌曲、歌手、专辑、歌单',
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _onSubmitFromKeyboard(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              '取消',
              style: TextStyle(
                color: colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: AdaptiveContentPadding(
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: widget.auth,
                builder: (context, _) => _buildBody(context),
              ),
            ),
            // 桌面端内容区已有常驻 DesktopPlayerBar，MiniPlayerSlot 在桌面
            // 形态下不挂载，避免内容区底部叠两层播放条。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final text = _controller.text.trim();

    return Column(
      children: [
        // 平台切换栏（酷狗 / 网易云 / WebDAV）
        _PlatformSelector(platform: _platform, onChanged: _switchPlatform),
        // 搜索类型切换：酷狗支持全 5 种，网易云支持歌曲 / MV（对齐 PC 端）
        if ((text.isNotEmpty || _searched) &&
            (_platform == _SearchPlatform.kugou ||
                _platform == _SearchPlatform.netease))
          _SearchTypeSelector(
            type: _searchType,
            types: _platform == _SearchPlatform.netease
                ? const [_SearchType.song, _SearchType.mv]
                : _SearchType.values,
            onChanged: _switchSearchType,
          ),
        Expanded(child: _buildContent(context, text)),
      ],
    );
  }

  Widget _buildSongResultsWithToolbar(BuildContext context) {
    final palette = context.ncPalette;
    final selectedSongs = _selectedSongs;
    final allSelected =
        _results.isNotEmpty && selectedSongs.length == _results.length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
          child: !_batchMode
              ? Row(
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        if (_results.isNotEmpty) {
                          widget.player.playSong(_results.first, queue: _results);
                        }
                      },
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 16),
                      label: Text(
                        '播放全部 (${_results.length})',
                        style: AppTextStyles.tabular(
                          const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                    const Spacer(),
                    OutlinedButton.icon(
                      onPressed: () {
                        setState(() {
                          _batchMode = true;
                          _selectedSongKeys.clear();
                        });
                      },
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        side: BorderSide(
                          color: palette.borderHairline,
                          width: AppBorder.hairline,
                        ),
                      ),
                      icon: const Icon(Icons.checklist_rounded, size: 15),
                      label: const Text('批量操作', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: _toggleSelectAllSongs,
                        child: Text(
                          allSelected ? '取消全选' : '全选',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      Text(
                        '已选 ${selectedSongs.length} 首',
                        style: AppTextStyles.tabular(
                          TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: selectedSongs.isEmpty
                            ? null
                            : () {
                                widget.player.playSong(
                                  selectedSongs.first,
                                  queue: selectedSongs,
                                );
                                Toast.success(
                                  '开始播放选中的 ${selectedSongs.length} 首歌曲',
                                );
                                setState(() {
                                  _batchMode = false;
                                  _selectedSongKeys.clear();
                                });
                              },
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const Text('播放', style: TextStyle(fontSize: 12)),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: selectedSongs.isEmpty
                            ? null
                            : () async {
                                final added = await widget.player
                                    .addSongsToQueue(selectedSongs);
                                if (!mounted) return;
                                Toast.success('已将 $added 首歌曲加入播放队列');
                                setState(() {
                                  _batchMode = false;
                                  _selectedSongKeys.clear();
                                });
                              },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const Text(
                          '加入队列',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: selectedSongs.isEmpty
                            ? null
                            : _batchDownloadSelected,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const Text(
                          '批量下载',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _batchMode = false;
                            _selectedSongKeys.clear();
                          });
                        },
                        child: const Text('完成', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ),
        ),
        Expanded(
          child: SearchSongResults(
            songs: _results,
            onPlay: _playSong,
            isLiked: (song) => widget.auth.isLiked(song),
            onLikeTap: (song) => toggleLikeWithFeedback(widget.auth, song),
            auth: widget.auth,
            player: widget.player,
            onViewArtist: _openArtist,
            selectionMode: _batchMode,
            selectedKeys: _selectedSongKeys,
            onToggleSelect: _toggleSelectSong,
          ),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context, String text) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_searched && text.isNotEmpty) {
      // 搜索失败：与"真无结果"区分，展示错误提示与重试（catch 已清空结果列表）。
      if (_searchError != null) {
        return _SearchErrorView(
          keyword: text,
          onRetry: () => _search(text),
        );
      }
      // 网易云支持歌曲与 MV；WebDAV 只搜歌曲
      if (_platform == _SearchPlatform.netease) {
        if (_searchType == _SearchType.mv) {
          return _mvResults.isEmpty
              ? _EmptyResults(keyword: text, noun: 'MV')
              : _MvResults(mvs: _mvResults, onPlay: _playMv);
        }
        return _results.isEmpty
            ? _EmptyResults(keyword: text)
            : _buildSongResultsWithToolbar(context);
      }
      if (_platform == _SearchPlatform.webdav) {
        final webDav = widget.player.webDavController;
        if (webDav == null || !webDav.isConfigured) {
          return _WebDavNotConfiguredView(
            onConfigure: () {
              if (webDav != null) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => WebDavSettingsPage(controller: webDav),
                  ),
                );
              } else {
                Toast.info('WebDAV 控制器未就绪');
              }
            },
          );
        }
        if (webDav.allSongs.isEmpty) {
          return _WebDavEmptyLibraryView(
            onSync: () async {
              setState(() => _loading = true);
              await webDav.sync();
              if (mounted) {
                _search(text);
              }
            },
          );
        }
        return _results.isEmpty
            ? _EmptyResults(keyword: text)
            : _buildSongResultsWithToolbar(context);
      }
      // 酷狗按类型显示
      switch (_searchType) {
        case _SearchType.song:
          return _results.isEmpty
              ? _EmptyResults(keyword: text)
              : _buildSongResultsWithToolbar(context);
        case _SearchType.artist:
          return _artistResults.isEmpty
              ? _EmptyResults(keyword: text, noun: '歌手')
              : _ArtistResults(
                  artists: _artistResults,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                );
        case _SearchType.album:
          return _albumResults.isEmpty
              ? _EmptyResults(keyword: text, noun: '专辑')
              : _AlbumResults(
                  albums: _albumResults,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                );
        case _SearchType.playlist:
          return _playlistResults.isEmpty
              ? _EmptyResults(keyword: text, noun: '歌单')
              : _PlaylistResults(
                  playlists: _playlistResults,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                );
        case _SearchType.mv:
          return _mvResults.isEmpty
              ? _EmptyResults(keyword: text, noun: 'MV')
              : _MvResults(mvs: _mvResults, onPlay: _playMv);
      }
    }

    if (text.isEmpty) {
      if (_hotLoading) {
        return const _HotSearchSkeleton();
      }

      // 热搜加载失败：给出重试入口，避免面板永久空白。
      if (_hotFailed && _hotCategories.isEmpty) {
        return Center(
          child: TextButton.icon(
            onPressed: _loadHotKeywords,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        );
      }

      if (_platform == _SearchPlatform.webdav) {
        final webDav = widget.player.webDavController;
        if (webDav == null || !webDav.isConfigured) {
          return _WebDavNotConfiguredView(
            onConfigure: () {
              if (webDav != null) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => WebDavSettingsPage(controller: webDav),
                  ),
                );
              } else {
                Toast.info('WebDAV 控制器未就绪');
              }
            },
          );
        }
        if (webDav.allSongs.isEmpty) {
          return _WebDavEmptyLibraryView(
            onSync: () async {
              setState(() => _loading = true);
              await webDav.sync();
              if (mounted) {
                setState(() => _loading = false);
              }
            },
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
          children: [
            Row(
              children: [
                Icon(
                  Icons.cloud_done_rounded,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  'WebDAV 曲库（共 ${webDav.allSongs.length} 首）',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () async {
                    setState(() => _loading = true);
                    await webDav.sync();
                    if (mounted) {
                      setState(() => _loading = false);
                    }
                  },
                  icon: const Icon(Icons.sync_rounded, size: 16),
                  label: const Text('重新同步'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final song in webDav.allSongs.take(50))
              AppSongRow(
                song: song,
                player: widget.player,
                onTap: () => _playSong(song),
              ),
          ],
        );
      }

      final size = MediaQuery.sizeOf(context);
      final isLandscape = size.width > size.height;
      // 三列热搜布局是车机专属，普通横屏走下面的标准布局。
      final isCarMode = isLandscape && ThemeController.instance.carModeEnabled;

      if (isCarMode) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
          children: [
            if (_searchHistory.isNotEmpty) ...[
              Row(
                children: [
                  Text(
                    '搜索历史',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                      fontSize: 18,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_searchHistory.length > 6) ...[
                    MouseRegion(
                      cursor: isDesktopFormFactor
                          ? SystemMouseCursors.click
                          : MouseCursor.defer,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _historyExpanded = !_historyExpanded),
                        child: Icon(
                          _historyExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  MouseRegion(
                    cursor: isDesktopFormFactor
                        ? SystemMouseCursors.click
                        : MouseCursor.defer,
                    child: GestureDetector(
                      onTap: () async {
                        await _historyService.clear();
                        _loadSearchHistory();
                        if (mounted) {
                          Toast.show('已清空搜索历史', type: ToastType.info);
                        }
                      },
                      child: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: (_historyExpanded
                        ? _searchHistory
                        : _searchHistory.take(6))
                    .map((keyword) {
                  return _HistoryChip(
                    keyword: keyword,
                    onTap: () => _onKeywordTap(keyword),
                    onDelete: () async {
                      await _historyService.remove(keyword);
                      _loadSearchHistory();
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 24),
            ],
            if (_hotCategories.isNotEmpty) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (
                    var i = 0;
                    i < math.min(3, _hotCategories.length);
                    i++
                  ) ...[
                    Expanded(
                      child: _CarHotSearchColumn(
                        category: _hotCategories[i],
                        onTap: _onKeywordTap,
                      ),
                    ),
                    if (i < math.min(3, _hotCategories.length) - 1)
                      const SizedBox(width: 24),
                  ],
                ],
              ),
            ],
          ],
        );
      }

      // 历史记录 + 热搜面板：统一为网易云经典 1px 发丝边框卡片
      final palette = context.ncPalette;
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final colorScheme = Theme.of(context).colorScheme;
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
        children: [
          if (_searchHistory.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: palette.bgSurface,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(
                  color: palette.borderHairline,
                  width: AppBorder.hairline,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withValues(alpha: isDark ? .18 : .10),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.history_rounded, size: 16, color: colorScheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '搜索历史',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w900,
                                fontSize: 16,
                              ),
                        ),
                      ),
                      if (_searchHistory.length > 6) ...[
                        MouseRegion(
                          cursor: isDesktopFormFactor
                              ? SystemMouseCursors.click
                              : MouseCursor.defer,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() => _historyExpanded = !_historyExpanded),
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: .08)
                                    : colorScheme.surfaceContainerHighest.withValues(alpha: .9),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                _historyExpanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 16,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      MouseRegion(
                        cursor: isDesktopFormFactor
                            ? SystemMouseCursors.click
                            : MouseCursor.defer,
                        child: GestureDetector(
                          onTap: () async {
                            await _historyService.clear();
                            _loadSearchHistory();
                            if (mounted) {
                              Toast.show('已清空搜索历史', type: ToastType.info);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: isDark ? Colors.white.withValues(alpha: .08) : colorScheme.surfaceContainerHighest.withValues(alpha: .9),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.delete_outline_rounded, size: 16, color: colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: (_historyExpanded
                            ? _searchHistory
                            : _searchHistory.take(6))
                        .map((keyword) {
                      return _HistoryChip(
                        keyword: keyword,
                        onTap: () => _onKeywordTap(keyword),
                        onDelete: () async {
                          await _historyService.remove(keyword);
                          _loadSearchHistory();
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (_hotCategories.isEmpty)
            const SizedBox.shrink()
          else
            Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              decoration: BoxDecoration(
                color: palette.bgSurface,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(
                  color: palette.borderHairline,
                  width: AppBorder.hairline,
                ),
              ),
              child: _HotSearchPanel(
                categories: _hotCategories,
                onTap: _onKeywordTap,
              ),
            ),
        ],
      );
    }

    if (_suggestions.isNotEmpty) {
      return _SuggestionList(suggestions: _suggestions, onTap: _onKeywordTap);
    }

    return const SizedBox.shrink();
  }
}

/// 平台切换选择器。
class _PlatformSelector extends StatelessWidget {
  const _PlatformSelector({required this.platform, required this.onChanged});

  final _SearchPlatform platform;
  final ValueChanged<_SearchPlatform> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
      child: Row(
        children: [
          for (final p in _SearchPlatform.values) ...[
            MouseRegion(
              cursor: isDesktopFormFactor
                  ? SystemMouseCursors.click
                  : MouseCursor.defer,
              child: GestureDetector(
                onTap: () => onChanged(p),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: platform == p
                        ? colorScheme.primary
                        : colorScheme.surfaceContainerHighest.withValues(
                            alpha: .5,
                          ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    p == _SearchPlatform.kugou
                        ? '酷狗'
                        : p == _SearchPlatform.netease
                            ? '网易云'
                            : 'WebDAV',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: platform == p
                          ? colorScheme.onPrimary
                          : colorScheme.onSurfaceVariant,
                      fontWeight: platform == p
                          ? (isDesktopFormFactor
                              ? FontWeight.w700
                              : FontWeight.w800)
                          : FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
        ],
      ),
    );
  }
}

class _WebDavNotConfiguredView extends StatelessWidget {
  const _WebDavNotConfiguredView({required this.onConfigure});

  final VoidCallback onConfigure;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 56,
              color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
            ),
            const SizedBox(height: 16),
            Text(
              'WebDAV 云盘音源未配置',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              '配置 WebDAV 服务器后，即可搜索并点播自己的云端音乐',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onConfigure,
              icon: const Icon(Icons.settings_rounded, size: 18),
              label: const Text('前往配置 WebDAV'),
            ),
          ],
        ),
      ),
    );
  }
}

class _WebDavEmptyLibraryView extends StatelessWidget {
  const _WebDavEmptyLibraryView({required this.onSync});

  final VoidCallback onSync;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sync_problem_rounded,
              size: 56,
              color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
            ),
            const SizedBox(height: 16),
            Text(
              'WebDAV 曲库尚未扫描或为空',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              '点击下方按钮立即扫描 WebDAV 服务器音频文件',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onSync,
              icon: const Icon(Icons.sync_rounded, size: 18),
              label: const Text('立即同步曲库'),
            ),
          ],
        ),
      ),
    );
  }
}

class _HotSearchSkeleton extends StatelessWidget {
  const _HotSearchSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 160),
      children: [
        _SkeletonBlock(height: 22, width: 80),
        const SizedBox(height: 14),
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: 6,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, _) =>
                const _SkeletonBlock(height: 32, width: 72, radius: 16),
          ),
        ),
        const SizedBox(height: 22),
        for (var i = 0; i < 10; i++) ...[
          Padding(
            padding: EdgeInsets.only(bottom: i < 9 ? 10 : 0),
            child: Row(
              children: [
                const _SkeletonBlock(height: 16, width: 22),
                const SizedBox(width: 14),
                const Expanded(child: _SkeletonBlock(height: 16)),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SkeletonBlock extends StatefulWidget {
  const _SkeletonBlock({this.height = 16, this.width, this.radius = 4});

  final double height;
  final double? width;
  final double radius;

  @override
  State<_SkeletonBlock> createState() => _SkeletonBlockState();
}

class _SkeletonBlockState extends State<_SkeletonBlock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _animation = Tween(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOutSine),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, _) {
        final alpha = isDark
            ? .06 + _animation.value * .08
            : .08 + _animation.value * .10;
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            color: Theme.of(
              context,
            ).colorScheme.onSurface.withValues(alpha: alpha),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        );
      },
    );
  }
}

class _HotSearchPanel extends StatefulWidget {
  const _HotSearchPanel({required this.categories, required this.onTap});

  final List<SearchHotCategory> categories;
  final ValueChanged<String> onTap;

  @override
  State<_HotSearchPanel> createState() => _HotSearchPanelState();
}

class _HotSearchPanelState extends State<_HotSearchPanel> {
  late final PageController _pageController = PageController();
  var _page = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  // tab 点击 / 左右箭头：翻到指定榜（300ms easeOutCubic）。
  // 横滑由 PageView 自己跟手 + 松手吸附，松手后 onPageChanged 回写 _page，
  // 切页动画由手势驱动，用户一定感知得到，不会再"一闪而过"。
  void _goToPage(int index, int total) {
    final next = index.clamp(0, total - 1);
    if (next == _page) return;
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.categories;
    if (categories.isEmpty) return const SizedBox.shrink();
    final page = _page.clamp(0, categories.length - 1);
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: colorScheme.primary.withValues(alpha: isDark ? .18 : .10),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.local_fire_department_rounded, size: 16, color: colorScheme.primary),
            ),
            const SizedBox(width: 10),
            Text(
              '热搜',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
            ),
            const Spacer(),
            // 当前榜单计数 + 左右切换箭头：切换方式一目了然，
            // 与 tab 点击、横滑手势三路同走 _goToPage。
            Text(
              '${page + 1} / ${categories.length}',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
            ),
            const SizedBox(width: 6),
            _HotPageArrow(
              icon: Icons.chevron_left_rounded,
              enabled: page > 0,
              onTap: () => _goToPage(page - 1, categories.length),
            ),
            const SizedBox(width: 4),
            _HotPageArrow(
              icon: Icons.chevron_right_rounded,
              enabled: page < categories.length - 1,
              onTap: () => _goToPage(page + 1, categories.length),
            ),
          ],
        ),
        const SizedBox(height: 12),
        // 分段胶囊 tab 条：与首页顶部 tab 同一语言，选中态为立体白卡。
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: .06)
                : colorScheme.surfaceContainerHighest.withValues(alpha: .55),
            borderRadius: BorderRadius.circular(14),
          ),
          child: SizedBox(
            height: 34,
            child: HorizontalWheelScroll(
              builder: (context, controller) => ListView.separated(
                controller: controller,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.zero,
                itemCount: categories.length,
                separatorBuilder: (_, _) => const SizedBox(width: 4),
                itemBuilder: (context, index) {
                  final active = index == page;
                  return _CategoryTab(
                    label: categories[index].name,
                    active: active,
                    onTap: () => _goToPage(index, categories.length),
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        // 榜单区锁高 360（约八行半：露出半行暗示榜内可滚），tab 条常驻可见，
        // 切榜时用户始终看得到自己在哪个榜。
        // 之前随内容撑高：榜单一长 tab 就被顶出屏幕，横滑切榜只剩内容一闪，
        // 用户感知不到切换。现在用真 PageView：横滑跟手 + 松手吸附。
        SizedBox(
          height: 360,
          child: HorizontalWheelPageScroll(
            controller: _pageController,
            child: PageView.builder(
              controller: _pageController,
              onPageChanged: (i) => setState(() => _page = i),
              itemCount: categories.length,
              itemBuilder: (context, index) {
                return _CategoryKeywordList(
                  keywords: categories[index].keywords,
                  onTap: widget.onTap,
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// 热搜头部左右切榜小箭头：28 见方圆角，与标题行图标底同一语言。
class _HotPageArrow extends StatelessWidget {
  const _HotPageArrow({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        mouseCursor: enabled
            ? (isDesktopFormFactor ? SystemMouseCursors.click : null)
            : SystemMouseCursors.basic,
        borderRadius: BorderRadius.circular(9),
        onTap: enabled ? onTap : null,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: enabled
                ? colorScheme.primary.withValues(alpha: isDark ? .18 : .10)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(
            icon,
            size: 18,
            color: enabled
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant.withValues(alpha: .35),
          ),
        ),
      ),
    );
  }
}

class _CategoryTab extends StatelessWidget {
  const _CategoryTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      decoration: BoxDecoration(
        color: active
            ? (isDark ? colorScheme.primary.withValues(alpha: .20) : Colors.white)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        border: active && !isDark
            ? Border.all(color: colorScheme.primary.withValues(alpha: .18), width: 1)
            : null,
        boxShadow: active && !isDark
            ? [BoxShadow(color: Colors.black.withValues(alpha: .06), blurRadius: 8, offset: const Offset(0, 2))]
            : null,
      ),
      child: InkWell(
        mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: active ? colorScheme.primary : colorScheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                  fontSize: 13,
                ),
          ),
        ),
      ),
    );
  }
}

class _CategoryKeywordList extends StatelessWidget {
  const _CategoryKeywordList({required this.keywords, required this.onTap});

  final List<SearchHotKeyword> keywords;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 榜内可滚：父级锁高 360，超出的行在这里滚，tab 条不受影响。
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: keywords.length,
      itemBuilder: (context, index) {
        final item = keywords[index];
        final rank = index + 1;
        return InkWell(
          mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
          onTap: () => onTap(item.keyword),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Text(
                        '$rank',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: _rankWeight(rank),
                          color: _rankColor(rank, colorScheme),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        item.keyword,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (rank <= 3 && item.reason != null && item.reason!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: _rankColor(
                            rank,
                            colorScheme,
                          ).withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '热',
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: _rankColor(rank, colorScheme),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
      },
    );
  }

  FontWeight _rankWeight(int rank) {
    return rank <= 3 ? FontWeight.w900 : FontWeight.w600;
  }

  Color _rankColor(int rank, ColorScheme colorScheme) {
    return rank <= 3 ? colorScheme.primary : colorScheme.onSurfaceVariant;
  }
}

class _SuggestionList extends StatelessWidget {
  const _SuggestionList({required this.suggestions, required this.onTap});

  final List<String> suggestions;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.card),
          border: Border.all(
            color: palette.borderHairline,
            width: AppBorder.hairline,
          ),
        ),
        child: Material(
          color: palette.bgSurface,
          borderRadius: BorderRadius.circular(AppRadius.card),
          clipBehavior: Clip.antiAlias,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 6),
            shrinkWrap: true,
            itemCount: suggestions.length,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              indent: 52,
              color: palette.borderHairline,
            ),
            itemBuilder: (context, index) {
              final keyword = suggestions[index];
              return ListTile(
                mouseCursor:
                    isDesktopFormFactor ? SystemMouseCursors.click : null,
                dense: true,
                leading: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.search_rounded, size: 15, color: palette.accent),
                ),
                title: Text(
                  keyword,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          onTap: () => onTap(keyword),
        );
      },
          ),
        ),
      ),
    );
  }
}

class _EmptyResults extends StatelessWidget {
  const _EmptyResults({required this.keyword, this.noun = '歌曲'});

  final String keyword;

  /// 结果类型名（歌曲/歌手/专辑/歌单），驱动"没有找到相关XX"文案。
  final String noun;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 60, 28, 160),
      child: Column(
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 48,
            color: colorScheme.primary.withValues(alpha: .64),
          ),
          const SizedBox(height: 14),
          Text(
            '没有找到「$keyword」相关$noun',
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            '换个关键词试试',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 搜索失败视图：与空结果视图同版式，附加重试按钮。
class _SearchErrorView extends StatelessWidget {
  const _SearchErrorView({required this.keyword, required this.onRetry});

  final String keyword;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 60, 28, 160),
      child: Column(
        children: [
          Icon(
            Icons.wifi_off_rounded,
            size: 48,
            color: colorScheme.primary.withValues(alpha: .64),
          ),
          const SizedBox(height: 14),
          Text(
            '「$keyword」搜索失败',
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            '网络开小差了，请检查网络后重试',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

/// 搜索历史标签 Chip。
///
/// 左侧为关键词，右侧带一个删除小图标；整体可点击触发搜索。
class _HistoryChip extends StatelessWidget {
  const _HistoryChip({
    required this.keyword,
    required this.onTap,
    required this.onDelete,
  });

  final String keyword;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: .08) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? Colors.white.withValues(alpha: .10) : colorScheme.outlineVariant.withValues(alpha: .45),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .14 : .05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.only(left: 12, top: 6, bottom: 6, right: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  keyword,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(width: 6),
                MouseRegion(
                  cursor: isDesktopFormFactor
                      ? SystemMouseCursors.click
                      : MouseCursor.defer,
                  child: GestureDetector(
                    onTap: onDelete,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: isDark ? Colors.white.withValues(alpha: .10) : colorScheme.surfaceContainerHighest.withValues(alpha: .9),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.close_rounded, size: 12, color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CarHotSearchColumn extends StatelessWidget {
  const _CarHotSearchColumn({required this.category, required this.onTap});

  final SearchHotCategory category;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          category.name,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w900,
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 12),
        ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: math.min(6, category.keywords.length),
          itemBuilder: (context, index) {
            final item = category.keywords[index];
            final rank = index + 1;
            return InkWell(
              onTap: () => onTap(item.keyword),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      child: Text(
                        '$rank',
                        style: TextStyle(
                          fontWeight: rank <= 3
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: rank <= 3
                              ? Colors.redAccent
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        item.keyword,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 搜索类型选择器
// ---------------------------------------------------------------------------

class _SearchTypeSelector extends StatelessWidget {
  const _SearchTypeSelector({
    required this.type,
    required this.onChanged,
    this.types = _SearchType.values,
  });

  final _SearchType type;
  final ValueChanged<_SearchType> onChanged;
  final List<_SearchType> types;

  static const _labels = {
    _SearchType.song: '歌曲',
    _SearchType.artist: '歌手',
    _SearchType.album: '专辑',
    _SearchType.playlist: '歌单',
    _SearchType.mv: 'MV',
  };

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
      child: Row(
        children: [
          for (final t in types) ...[
            MouseRegion(
              cursor: isDesktopFormFactor
                  ? SystemMouseCursors.click
                  : MouseCursor.defer,
              child: GestureDetector(
                onTap: () => onChanged(t),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: type == t
                        ? colorScheme.primary.withValues(alpha: .12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: type == t
                          ? colorScheme.primary.withValues(alpha: .4)
                          : colorScheme.outlineVariant.withValues(alpha: .5),
                    ),
                  ),
                  child: Text(
                    _labels[t]!,
                    style: TextStyle(
                      fontSize: 13,
                      color: type == t
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                      fontWeight: type == t
                          ? (isDesktopFormFactor
                              ? FontWeight.w700
                              : FontWeight.w800)
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// MV 搜索结果
// ---------------------------------------------------------------------------

class _MvResults extends StatelessWidget {
  const _MvResults({required this.mvs, required this.onPlay});

  final List<MvInfo> mvs;
  final ValueChanged<MvInfo> onPlay;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 260,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 16 / 11.6, // 16:9 封面 + 标题/歌手两行
      ),
      itemCount: mvs.length,
      itemBuilder: (context, index) {
        final mv = mvs[index];
        return MvCard(mv: mv, onTap: () => onPlay(mv));
      },
    );
  }
}

// ---------------------------------------------------------------------------
// 歌手搜索结果
// ---------------------------------------------------------------------------

class _ArtistResults extends StatelessWidget {
  const _ArtistResults({
    required this.artists,
    required this.api,
    required this.auth,
    required this.player,
  });

  final List<SearchArtistResult> artists;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: artists.length,
      itemBuilder: (context, index) {
        final artist = artists[index];
        return MouseRegion(
          cursor: isDesktopFormFactor
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ArtistDetailPage(
                  api: api,
                  auth: auth,
                  artist: ArtistRef(id: artist.id, name: artist.name),
                  player: player,
                ),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Artwork(
                  url: artist.avatarUrl,
                  size: 52,
                  borderRadius: 26,
                  icon: Icons.person_rounded,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        artist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      if (artist.songCount > 0) ...[
                        const SizedBox(height: 2),
                        Text(
                          '${artist.songCount} 首歌曲',
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                ),
              ],
            ),
          ),
        ),
      );
    },
    );
  }
}

// ---------------------------------------------------------------------------
// 专辑搜索结果
// ---------------------------------------------------------------------------

class _AlbumResults extends StatelessWidget {
  const _AlbumResults({
    required this.albums,
    required this.api,
    required this.auth,
    required this.player,
  });

  final List<SearchAlbumResult> albums;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: albums.length,
      itemBuilder: (context, index) {
        final album = albums[index];
        return MouseRegion(
          cursor: isDesktopFormFactor
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
            final playlist = PlaylistSummary(
              id: album.albumId,
              title: album.albumName,
              subtitle: album.artistName,
              coverUrl: album.coverUrl,
              // 标记专辑侧 ID，使 isCollectedAlbum/albumId 走专辑分支（/album/songs）。
              sourceListId: album.albumId,
            );
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => PlaylistDetailPage(
                  api: api,
                  auth: auth,
                  player: player,
                  playlist: playlist,
                ),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Artwork(url: album.coverUrl, size: 52, borderRadius: 8),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        album.albumName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (album.artistName.isNotEmpty) album.artistName,
                          if (album.songCount > 0) '${album.songCount} 首',
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                ),
              ],
            ),
          ),
        ),
      );
    },
    );
  }
}

// ---------------------------------------------------------------------------
// 歌单搜索结果
// ---------------------------------------------------------------------------

class _PlaylistResults extends StatelessWidget {
  const _PlaylistResults({
    required this.playlists,
    required this.api,
    required this.auth,
    required this.player,
  });

  final List<SearchPlaylistResult> playlists;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 播放量展示阈值：低于一万不展示（与推荐歌单卡片的惯例一致，
  /// 避免小歌单显示"0 次播放"的噪声）。
  static String? _formatPlayCount(int count) {
    if (count < 10000) return null;
    if (count < 100000000) {
      final yi = count / 10000;
      return yi >= 100
          ? '${yi.round()}万次播放'
          : '${yi.toStringAsFixed(1)}万次播放';
    }
    return '${(count / 100000000).toStringAsFixed(1)}亿次播放';
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: playlists.length,
      itemBuilder: (context, index) {
        final playlist = playlists[index];
        final playCountText = _formatPlayCount(playlist.playCount);
        return MouseRegion(
          cursor: isDesktopFormFactor
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => PlaylistDetailPage(
                    api: api,
                    auth: auth,
                    player: player,
                    playlist: playlist.toPlaylistSummary(),
                  ),
                ),
              );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Artwork(
                    url: playlist.coverUrl,
                    size: 52,
                    borderRadius: 10,
                    icon: Icons.queue_music_rounded,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          playlist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (playlist.creatorName.isNotEmpty)
                              playlist.creatorName,
                            if (playlist.songCount > 0) '${playlist.songCount} 首',
                            ?playCountText,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
