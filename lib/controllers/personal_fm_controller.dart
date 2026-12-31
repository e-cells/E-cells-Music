import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/music_models.dart';
import '../services/music_api.dart';
import '../services/playback_history_service.dart';
import 'player_controller.dart';

/// 私人漫游 FM 调频频道（对齐网易云私人漫游三风味电台）。
enum PersonalFmMode {
  normal(
    apiValue: 'normal',
    label: '默认漫游',
    desc: '全曲库个性化随机漫游，随播随补',
    minFreq: 94.0,
    maxFreq: 102.0,
  ),
  familiar(
    apiValue: 'familiar',
    label: '熟悉旋律',
    desc: '偏爱常听与红心风味，重温心动好歌',
    minFreq: 88.5,
    maxFreq: 95.5,
  ),
  small(
    apiValue: 'small',
    label: '小众发现',
    desc: '跳出日常听歌气泡，探索冷门宝藏曲目',
    minFreq: 101.5,
    maxFreq: 107.8,
  );

  const PersonalFmMode({
    required this.apiValue,
    required this.label,
    required this.desc,
    required this.minFreq,
    required this.maxFreq,
  });

  final String apiValue;
  final String label;
  final String desc;
  final double minFreq;
  final double maxFreq;
}

/// 私人漫游 FM 控制器（网易云风格纯盲盒电台模式）：
/// - 三频道（默认漫游 / 熟悉旋律 / 小众发现）各自维护独立缓冲池与游标，杜绝跨频道列表残留污染；
/// - 「熟悉旋律」内置三级高可靠音源兜底：上游 `familiar` → 本地常听历史 / 红心种子 + AI 相似扩散 → `normal` 默认流，确保未登录或冷启动时点击依然 100% 可切歌；
/// - 漫游激活或播放器正在出声播放时，切换到任意其他漫游频道自动切歌起播；再次点击当前正在播放的频道自动切下一首；
/// - 底层缓冲队列仅服务于无缝切歌与预缓存，UI 与全局队列面板均不剧透待播列表；
/// - 漫游激活态下后台自动补货（剩余 <= 8 首时续拉）并静默同步至全局播放队列；
/// - 维护本次会话「刚听过」历史（仅记录已播曲目，最多 20 首）与「不感兴趣」垃圾桶上报剔除。
class PersonalFmController extends ChangeNotifier {
  PersonalFmController({
    required MusicApi api,
    required PlayerController player,
    math.Random? random,
    PlaybackHistoryService? historyService,
    Set<String> Function()? likedHashesProvider,
  }) : _api = api,
       _player = player,
       _random = random ?? math.Random(),
       _historyService = historyService,
       _likedHashesProvider = likedHashesProvider {
    _byPlayer[_player] = this;
    _player.addListener(_handlePlayerChanged);
  }

  static PersonalFmController? _shared;
  static final Expando<PersonalFmController> _byPlayer =
      Expando<PersonalFmController>('PersonalFmController');

  /// 查询绑定在指定 [player] 上的私人漫游控制器（供全局队列弹层检测盲盒漫游态，无需侵入 PlayerController 接口）。
  static PersonalFmController? ofPlayer(PlayerController player) =>
      _byPlayer[player];

  /// 全局复用的私人漫游控制器（同一会话内保持电台缓冲池与「刚听过」历史）。
  static PersonalFmController obtain({
    required MusicApi api,
    required PlayerController player,
    Set<String> Function()? likedHashesProvider,
  }) {
    final existing = _shared;
    if (existing != null &&
        identical(existing._api, api) &&
        identical(existing._player, player)) {
      if (likedHashesProvider != null) {
        existing._likedHashesProvider = likedHashesProvider;
      }
      return existing;
    }
    existing?.dispose();
    final created = PersonalFmController(
      api: api,
      player: player,
      likedHashesProvider: likedHashesProvider,
    );
    _shared = created;
    return created;
  }

  final MusicApi _api;
  final PlayerController _player;
  final math.Random _random;
  final PlaybackHistoryService? _historyService;
  Set<String> Function()? _likedHashesProvider;
  final Set<String> _dislikedKeys = <String>{};

  final Map<PersonalFmMode, List<Song>> _pools =
      <PersonalFmMode, List<Song>>{};
  final Map<PersonalFmMode, int> _cursors = <PersonalFmMode, int>{};

  PersonalFmMode _mode = PersonalFmMode.normal;
  PersonalFmMode? _playingMode;
  List<Song> _activeQueueSongs = const [];
  List<Song> _history = const [];
  bool _loading = false;
  bool _fmActive = false;
  String? _lastError;
  int _reqSeq = 0;
  bool _disposed = false;

  PersonalFmMode get mode => _mode;
  PersonalFmMode? get playingMode => _playingMode;
  String get playingModeLabel => (_playingMode ?? _mode).label;
  List<Song> get songs => _pools[_mode] ?? const [];
  List<Song> get history => _history;
  bool get isLoading => _loading;

  /// 全局播放器当前是否正处于私人 FM 盲盒漫游队列中。
  bool get isFmActive => _fmActive;
  int get cursor => _cursors[_mode] ?? 0;
  String? get lastError => _lastError;

  /// 当前选中的频道是否即为全局播放器正在承载的漫游频道。
  bool get isCurrentChannelActive => _fmActive && _playingMode == _mode;

  /// 当前选中频道的曲目是否已载入全局播放器。
  bool get isCurrentChannelLoaded {
    if (!isCurrentChannelActive) return false;
    final cur = _player.currentSong;
    if (cur == null) return false;
    final curKey = _trackKey(cur);
    final pool = songs;
    return curKey.isNotEmpty && pool.any((s) => _trackKey(s) == curKey);
  }

  /// 当前选中频道的曲目是否正在全局播放器中出声播放。
  bool get isCurrentChannelPlaying =>
      isCurrentChannelLoaded && _player.isPlaying;

  /// 当前频道盲盒舞台应展示的唯一单曲：已载入本频道时跟随全局播放器当前曲目，待机时展示当前频道候选首曲。
  Song? get displayTrack {
    if (isCurrentChannelLoaded && _player.currentSong != null) {
      return _player.currentSong;
    }
    final pool = songs;
    if (pool.isEmpty) return null;
    final idx = cursor.clamp(0, pool.length - 1);
    return pool[idx];
  }

  /// 当前全局激活的漫游曲目（若处于漫游态优先返回播放器当前曲目，否则回退至 [displayTrack]）。
  Song? get activeTrack {
    if (_fmActive && _player.currentSong != null) {
      return _player.currentSong;
    }
    return displayTrack;
  }

  /// 当前选中频道曲目是否正在播放（兼容旧调用方）。
  bool get isThisTrackPlaying => isCurrentChannelPlaying;

  /// 当前选中频道曲目是否已装载到播放器（兼容旧调用方）。
  bool get isThisTrackLoaded => isCurrentChannelLoaded;

  /// 按曲目与频道确定性计算 FM 频率（FNV-1a 算法）。
  static double calcTrackFrequency(Song? song, PersonalFmMode mode) {
    if (song == null) {
      return double.parse(
        ((mode.minFreq + mode.maxFreq) / 2).toStringAsFixed(1),
      );
    }
    final seed = song.hash.isNotEmpty
        ? song.hash
        : (song.id.isNotEmpty ? song.id : song.title);
    var h = 2166136261;
    for (var i = 0; i < seed.length; i++) {
      h ^= seed.codeUnitAt(i);
      h = (h * 16777619) & 0xFFFFFFFF;
    }
    final ratio = (h % 1000) / 1000.0;
    final value = mode.minFreq + ratio * (mode.maxFreq - mode.minFreq);
    return double.parse(value.toStringAsFixed(1));
  }

  static String _trackKey(Song song) {
    final raw = song.hash.isNotEmpty ? song.hash : song.id;
    return raw.toLowerCase();
  }

  List<Song> _poolOf(PersonalFmMode targetMode) =>
      _pools[targetMode] ?? const [];

  int _cursorOf(PersonalFmMode targetMode) => _cursors[targetMode] ?? 0;

  void _setCursorOf(PersonalFmMode targetMode, int value) {
    _cursors[targetMode] = value;
  }

  void _syncGlobalQueueForMode(PersonalFmMode targetMode) {
    if (!_disposed &&
        _fmActive &&
        _playingMode == targetMode &&
        _activeQueueSongs.isNotEmpty &&
        !_player.isPreparing) {
      // isPreparing 守卫：playSong 在途（loadSong 前）时 replaceQueue 会
      // 以旧的 currentIndex 重建系统队列，PC 端 SMTC 重推与随后的
      // loadSong 时序错位。延后到下一次 notify/补池收尾再同步。
      unawaited(_player.replaceQueue(_activeQueueSongs));
    }
  }

  /// 退出私人 FM 漫游激活态（例如用户在全局队列弹层点击「退出漫游」或切换到普通歌单时）。
  void exitFmMode() {
    if (!_fmActive && _playingMode == null && _activeQueueSongs.isEmpty) return;
    _fmActive = false;
    _playingMode = null;
    _activeQueueSongs = const [];
    _safeNotify();
  }

  /// 打开私人漫游页时调用：
  /// - 若后台正在播放某个漫游频道，自动对齐当前频道视图而不打断播放；
  /// - [autoPlay] 为 `true` 时进页自动开始漫游（对齐网易云私人 FM 原版直觉）；
  /// - 保留 [autoPlayIfIdle] 兼容控制器待机预热场景。
  Future<void> ensureReady({
    bool autoPlay = false,
    bool? autoPlayIfIdle,
  }) async {
    if (_fmActive && _playingMode != null) {
      final activeMode = _playingMode!;
      if (_mode != activeMode) {
        _mode = activeMode;
      }
      if (_activeQueueSongs.isNotEmpty) {
        _pools[activeMode] = _activeQueueSongs;
        final cur = _player.currentSong;
        final curKey = cur != null ? _trackKey(cur) : '';
        final idx = curKey.isNotEmpty
            ? _activeQueueSongs.indexWhere((s) => _trackKey(s) == curKey)
            : 0;
        if (idx >= 0) {
          _setCursorOf(activeMode, idx);
        }
        _safeNotify();
        return;
      }
    }

    final isIdle = !_player.isPlaying;
    final shouldPlay = autoPlayIfIdle != null
        ? (autoPlayIfIdle && isIdle)
        : autoPlay;

    if (songs.isEmpty) {
      if (!_loading) {
        await loadPool(mode: _mode, autoPlay: shouldPlay);
      }
      return;
    }
    if (shouldPlay && !isCurrentChannelPlaying) {
      await playAt(cursor);
    }
  }

  /// 用户主动起播当前频道。
  Future<void> startRoaming() async {
    if (songs.isNotEmpty) {
      await playAt(cursor);
      return;
    }
    if (!_loading) {
      await loadPool(mode: _mode, autoPlay: true);
    }
  }

  /// 「熟悉旋律」专属多级兜底音源：
  /// 当上游 `/personal/fm?mode=familiar` 在未登录或画像不足时返回空/极少曲目，
  /// 自动读取本地真实播放历史与红心种子扩散相似好歌，再兜底 `normal` 流，确保 100% 有歌可切。
  Future<List<Song>> _loadFamiliarFallbackSongs() async {
    final fallback = <Song>[];
    List<Song> localHistory = const [];
    try {
      final service = _historyService ?? PlaybackHistoryService();
      localHistory = await service
          .getHistory(limit: 80)
          .timeout(const Duration(seconds: 2), onTimeout: () => const <Song>[]);
    } catch (_) {
      localHistory = const [];
    }

    if (localHistory.isNotEmpty) {
      final likedHashes = _likedHashesProvider?.call() ?? const <String>{};
      final prioritized = <Song>[
        ...localHistory.where((s) => likedHashes.contains(s.hash)),
        ...localHistory.where((s) => !likedHashes.contains(s.hash)),
      ];
      final seeds = prioritized
          .map((s) => (s.albumAudioId ?? s.id).trim())
          .where((id) => id.isNotEmpty && int.tryParse(id) != null)
          .toSet()
          .take(8)
          .toList();

      List<Song> aiSongs = const [];
      if (seeds.isNotEmpty) {
        try {
          aiSongs = await _api.aiRecommend(seeds);
        } catch (_) {
          aiSongs = const [];
        }
      }

      final shuffledHistory = List<Song>.of(localHistory)..shuffle(_random);
      // 交错融合常听原曲与相似扩散新曲，贴合「熟悉旋律」常听+红心风味。
      final maxLen = math.max(shuffledHistory.length, aiSongs.length);
      for (var i = 0; i < maxLen; i++) {
        if (i < shuffledHistory.length) fallback.add(shuffledHistory[i]);
        if (i < aiSongs.length) fallback.add(aiSongs[i]);
      }
    }

    if (fallback.isEmpty) {
      try {
        final normalBatch = await _api.personalFm(
          action: 'play',
          mode: PersonalFmMode.normal.apiValue,
        );
        fallback.addAll(normalBatch);
      } catch (_) {}
    }

    return fallback;
  }

  /// 拉取/补充电台缓冲池（首批次立即可见，随后后台并发补足；若该频道正处于漫游播放态则静默同步全局队列）。
  Future<void> loadPool({
    PersonalFmMode? mode,
    bool autoPlay = false,
    bool append = false,
  }) async {
    final targetMode = mode ?? _mode;
    final isForPlayingQueue = _fmActive && _playingMode == targetMode;
    final seq = ++_reqSeq;
    _loading = true;
    _lastError = null;
    if (!append) {
      _pools[targetMode] = const [];
      _setCursorOf(targetMode, 0);
    }
    _safeNotify();

    final sourcePool = append
        ? (isForPlayingQueue ? _activeQueueSongs : _poolOf(targetMode))
        : const <Song>[];
    final baseList = List<Song>.of(sourcePool);
    final targetCount = append ? baseList.length + 24 : 45;
    final collected = List<Song>.of(baseList);
    final seen = <String>{
      ..._dislikedKeys,
      for (final s in baseList)
        if (_trackKey(s).isNotEmpty) _trackKey(s),
    };

    int appendBatch(List<Song> batch) {
      var added = 0;
      for (final song in batch) {
        if (collected.length >= targetCount) break;
        final key = _trackKey(song);
        if (key.isNotEmpty && seen.add(key)) {
          collected.add(song);
          added++;
        }
      }
      return added;
    }

    void commitPool() {
      final snapshot = List<Song>.unmodifiable(collected);
      _pools[targetMode] = snapshot;
      if (_fmActive && _playingMode == targetMode) {
        _activeQueueSongs = snapshot;
      }
    }

    try {
      final first = await _api
          .personalFm(action: 'play', mode: targetMode.apiValue)
          .catchError((Object _) => const <Song>[]);
      if (_disposed || seq != _reqSeq) return;
      var firstAdded = appendBatch(first);

      // 「熟悉旋律」首批次为空时（如未登录或上游熟悉画像冷启动），立即启用本地常听/红心 + AI 相似扩散 + 默认流三级兜底。
      // 「小众发现」首批次为空时（未登录/上游冷启动）回退默认漫游流，
      // 保证切频道必有歌可播（否则用户感知为「点了不切歌」）。
      if (collected.isEmpty &&
          (targetMode == PersonalFmMode.familiar ||
              targetMode == PersonalFmMode.small)) {
        final fallbackBatch = targetMode == PersonalFmMode.familiar
            ? await _loadFamiliarFallbackSongs()
            : await _api
                  .personalFm(
                    action: 'play',
                    mode: PersonalFmMode.normal.apiValue,
                  )
                  .catchError((Object _) => const <Song>[]);
        if (_disposed || seq != _reqSeq) return;
        firstAdded += appendBatch(fallbackBatch);
      }

      if (collected.isEmpty) {
        _lastError = '私人 FM 暂无推荐，请稍后再试';
        return;
      }

      commitPool();
      if (!append) _setCursorOf(targetMode, 0);
      _safeNotify();

      if (autoPlay) {
        if (_mode == targetMode) {
          await playAt(0);
        }
      } else if (append && firstAdded > 0) {
        _syncGlobalQueueForMode(targetMode);
      }

      // 后台并发补足缓冲池（最多 4 轮，每轮 2 并发），不阻塞首屏单曲展示与起播。
      // 注意：补池期间仅更新内存快照，循环全部收尾后再合并执行单次 replaceQueue，
      // 避免切频道新歌刚起播首秒内连续 4 次轰炸全局队列与 Android MediaSession IPC。
      var emptyRounds = 0;
      var totalBgAdded = 0;
      final maxRounds = append ? 2 : 4;
      for (
        var round = 0;
        round < maxRounds && collected.length < targetCount;
        round++
      ) {
        if (_disposed || seq != _reqSeq) return;
        final batches = await Future.wait(
          List.generate(
            2,
            (_) => _api
                .personalFm(action: 'play', mode: targetMode.apiValue)
                .catchError((Object _) => const <Song>[]),
          ),
        );
        if (_disposed || seq != _reqSeq) return;
        var roundAdded = 0;
        for (final batch in batches) {
          if (collected.length >= targetCount) break;
          roundAdded += appendBatch(batch);
        }
        if (roundAdded > 0) {
          emptyRounds = 0;
          totalBgAdded += roundAdded;
          commitPool();
          _safeNotify();
        } else {
          emptyRounds++;
          if (emptyRounds >= 2) break;
        }
      }
      if (!_disposed && seq == _reqSeq && totalBgAdded > 0) {
        _syncGlobalQueueForMode(targetMode);
      }
    } catch (error) {
      if (!_disposed && seq == _reqSeq) {
        _lastError = error.toString();
      }
    } finally {
      if (!_disposed && seq == _reqSeq) {
        _loading = false;
        _safeNotify();
      }
    }
  }

  /// 用户在 UI 上点击某个漫游频道标签：
  /// - 若当前正在播放任一漫游频道或全局播放器正在播放歌曲，切换频道默认**立即自动切歌起播**；
  /// - 若再次点击当前已选中的频道：未载入时立即起播本频道，已在播放本频道时直接切到下一首。
  Future<void> selectChannel(
    PersonalFmMode targetMode, {
    bool? autoPlay,
  }) async {
    final shouldAutoPlay =
        autoPlay ??
        (_fmActive || _player.isPlaying || _player.currentSong != null);
    if (targetMode == _mode) {
      if (!shouldAutoPlay && songs.isNotEmpty) return;
      if (!isCurrentChannelLoaded) {
        await startRoaming();
      } else {
        await nextTrackAction();
      }
      return;
    }
    await switchMode(targetMode, autoPlay: shouldAutoPlay);
  }

  /// 切换调频频道：
  /// - [autoPlay] 未显式指定时，若当前正在播放漫游频道或播放器正在出声播放，自动起播目标频道；
  /// - [autoPlay] 显式传 `false` 时，仅切换浏览频道准备候选流，保持后台漫游防剧透状态不丢失。
  Future<void> switchMode(
    PersonalFmMode nextMode, {
    bool? autoPlay,
  }) async {
    final effectiveAutoPlay = autoPlay ?? (_fmActive || _player.isPlaying);

    if (nextMode == _mode) {
      if (effectiveAutoPlay) {
        if (!isCurrentChannelLoaded) {
          await startRoaming();
        } else {
          await nextTrackAction();
        }
      } else if (songs.isEmpty && !_loading) {
        await loadPool(mode: nextMode, autoPlay: false);
      }
      return;
    }

    _mode = nextMode;
    _lastError = null;

    // 若切回后台正在播放的漫游频道且不要求重拉，直接恢复该频道缓冲池与当前曲目游标。
    if (_fmActive &&
        _playingMode == nextMode &&
        _activeQueueSongs.isNotEmpty) {
      ++_reqSeq;
      _loading = false;
      _pools[nextMode] = _activeQueueSongs;
      final cur = _player.currentSong;
      final curKey = cur != null ? _trackKey(cur) : '';
      final idx = curKey.isNotEmpty
          ? _activeQueueSongs.indexWhere((s) => _trackKey(s) == curKey)
          : 0;
      _setCursorOf(nextMode, idx >= 0 ? idx : 0);
      _safeNotify();
      if (effectiveAutoPlay && !_player.isPlaying) {
        await _player.togglePlay();
      }
      return;
    }

    // 目标频道已有独立缓存池时：需要自动起播则零等待秒切该频道游标曲目！
    final cachedPool = _poolOf(nextMode);
    if (cachedPool.isNotEmpty) {
      ++_reqSeq;
      _loading = false;
      final safeCursor = _cursorOf(nextMode).clamp(0, cachedPool.length - 1);
      _setCursorOf(nextMode, safeCursor);
      if (effectiveAutoPlay) {
        // 起播前先把漫游激活态对齐到目标频道：下面这次 notify 触发的重建
        // 里，isCurrentChannelLoaded 才不会因 _playingMode 仍是旧频道而
        // 判 false（表现为进度条/歌词瞬间禁用再恢复）。
        _fmActive = true;
        _playingMode = nextMode;
        _activeQueueSongs = cachedPool;
      }
      _safeNotify();
      if (effectiveAutoPlay) {
        await playAt(safeCursor);
        if (cachedPool.length - safeCursor <= 8 && !_loading) {
          unawaited(loadPool(mode: nextMode, append: true));
        }
      }
      return;
    }

    _setCursorOf(nextMode, 0);
    _safeNotify();
    await loadPool(mode: nextMode, autoPlay: effectiveAutoPlay);
  }

  /// 重新调频刷新当前浏览频道的候选缓冲池（若当前频道正在播放则刷新后自动续播新曲）。
  Future<void> refreshPool({bool? autoPlay}) async {
    if (_loading) return;
    final wasPlayingThisMode = isCurrentChannelPlaying;
    if (_playingMode == _mode) {
      exitFmMode();
    }
    _setCursorOf(_mode, 0);
    _safeNotify();
    await loadPool(
      mode: _mode,
      autoPlay: autoPlay ?? wasPlayingThisMode,
    );
  }

  /// 用户主动从指定位置起播当前浏览频道，并将漫游缓冲池挂载至全局播放器。
  Future<void> playAt(int index) async {
    final pool = songs;
    if (pool.isEmpty) return;
    final safeIdx = index.clamp(0, pool.length - 1);
    final target = pool[safeIdx];
    _fmActive = true;
    _playingMode = _mode;
    _activeQueueSongs = pool;
    _setCursorOf(_mode, safeIdx);
    _recordHistory(target);
    _safeNotify();
    await _player.playSong(target, queue: List<Song>.of(pool));
  }

  /// 播放 / 暂停当前频道曲目。
  Future<void> togglePlay() async {
    // 本频道曲目已交给播放器但仍在加载（isPreparing 期间 isPlaying 恒为
    // false）：起播已在途，任何点按都是「用户想播放」，重复 togglePlay 只
    // 会与在途起播竞争（被引擎忽略或把刚出声的歌暂停）。直接忽略。
    if (isCurrentChannelLoaded && _player.isPreparing) {
      return;
    }
    if (isCurrentChannelLoaded) {
      await _player.togglePlay();
      return;
    }
    await startRoaming();
  }

  /// 切到下一首漫游曲目（池耗尽或仅单曲时自动重拉新曲，保证切歌必生效）。
  Future<void> nextTrackAction() async {
    final pool = songs;
    if (pool.isEmpty) {
      await loadPool(mode: _mode, autoPlay: true);
      return;
    }
    final cur = displayTrack;
    final curKey = cur != null ? _trackKey(cur) : '';
    final idx = curKey.isNotEmpty
        ? pool.indexWhere((s) => _trackKey(s) == curKey)
        : cursor;

    if (pool.length <= 1 || idx >= pool.length - 1) {
      await loadPool(mode: _mode, append: true);
      final expanded = songs;
      final nextIdx = (idx >= 0 && idx + 1 < expanded.length) ? idx + 1 : 0;
      if (expanded.isNotEmpty) {
        await playAt(nextIdx);
      }
      return;
    }

    final nextIdx = idx >= 0 ? idx + 1 : 0;
    await playAt(nextIdx);
    if (songs.length - nextIdx <= 8 && !_loading) {
      unawaited(loadPool(mode: _mode, append: true));
    }
  }

  /// 随机调台并起播，返回选中的曲目。
  Future<Song?> tuneRandom() async {
    final pool = songs;
    if (pool.length <= 1) {
      await nextTrackAction();
      return displayTrack;
    }
    final cur = displayTrack;
    final curKey = cur != null ? _trackKey(cur) : '';
    var nextIdx = _random.nextInt(pool.length);
    if (_trackKey(pool[nextIdx]) == curKey) {
      nextIdx = (nextIdx + 1) % pool.length;
    }
    final picked = pool[nextIdx];
    await playAt(nextIdx);
    return picked;
  }

  /// 对指定曲目标记「不感兴趣」：上报 garbage、从池内剔除；若正是当前播放曲目则自动切下一首，若为待机候选则静默换下一首候选而不误起播。
  Future<Song?> dislikeSong(Song target) async {
    final key = _trackKey(target);
    if (key.isEmpty) return null;
    _dislikedKeys.add(key);

    final wasPlayingTarget =
        _fmActive &&
        _player.currentSong != null &&
        _trackKey(_player.currentSong!) == key;
    final reportMode = wasPlayingTarget && _playingMode != null
        ? _playingMode!
        : _mode;

    if (target.hash.isNotEmpty) {
      unawaited(
        _api
            .personalFm(
              action: 'garbage',
              mode: reportMode.apiValue,
              hash: target.hash,
              songId: target.albumAudioId,
            )
            .catchError((Object _) => const <Song>[]),
      );
    }

    final currentPool = songs;
    final prevBrowseIdx = currentPool.indexWhere((s) => _trackKey(s) == key);

    for (final entry in _pools.entries.toList()) {
      final filtered = entry.value.where((s) => _trackKey(s) != key).toList();
      if (filtered.length != entry.value.length) {
        _pools[entry.key] = List<Song>.unmodifiable(filtered);
        final c = _cursorOf(entry.key);
        if (c >= filtered.length && filtered.isNotEmpty) {
          _setCursorOf(entry.key, filtered.length - 1);
        }
      }
    }

    final prevActiveIdx = _activeQueueSongs.indexWhere(
      (s) => _trackKey(s) == key,
    );
    if (prevActiveIdx >= 0) {
      _activeQueueSongs = List<Song>.unmodifiable(
        _activeQueueSongs.where((s) => _trackKey(s) != key),
      );
    }
    _safeNotify();

    if (wasPlayingTarget) {
      if (_playingMode == _mode) {
        final remaining = songs;
        if (remaining.isNotEmpty) {
          final nextIdx = prevBrowseIdx >= 0
              ? prevBrowseIdx % remaining.length
              : 0;
          await playAt(nextIdx);
        } else {
          await loadPool(mode: _mode, autoPlay: true);
          return target;
        }
      } else if (_activeQueueSongs.isNotEmpty) {
        final nextIdx = prevActiveIdx >= 0
            ? prevActiveIdx % _activeQueueSongs.length
            : 0;
        final nextSong = _activeQueueSongs[nextIdx];
        _recordHistory(nextSong);
        _safeNotify();
        await _player.playSong(
          nextSong,
          queue: List<Song>.of(_activeQueueSongs),
        );
      } else if (_playingMode != null) {
        await loadPool(mode: _playingMode, autoPlay: true);
        return target;
      }
    } else {
      if (prevActiveIdx >= 0 && _playingMode != null) {
        _syncGlobalQueueForMode(_playingMode!);
      }
      if (songs.isEmpty && !_loading) {
        unawaited(loadPool(mode: _mode, autoPlay: false));
        return target;
      }
    }

    final activePoolToCheck = wasPlayingTarget && _playingMode != null
        ? _activeQueueSongs
        : songs;
    final replenishMode = wasPlayingTarget && _playingMode != null
        ? _playingMode!
        : _mode;
    if (activePoolToCheck.length <= 8 && !_loading) {
      unawaited(
        loadPool(
          mode: replenishMode,
          append: activePoolToCheck.isNotEmpty,
          autoPlay: false,
        ),
      );
    }
    return target;
  }

  /// 对当前展示曲目标记「不感兴趣」。
  Future<Song?> dislikeCurrent() {
    final target = displayTrack;
    if (target == null) return Future.value(null);
    return dislikeSong(target);
  }

  /// 回放「刚听过」列表中的历史曲目。
  Future<void> replayHistory(Song song) async {
    final key = _trackKey(song);
    final pool = songs;
    final idx = pool.indexWhere((s) => _trackKey(s) == key);
    if (idx >= 0) {
      await playAt(idx);
    } else {
      _pools[_mode] = List<Song>.unmodifiable([song, ...pool]);
      _safeNotify();
      await playAt(0);
    }
  }

  void _recordHistory(Song song) {
    final key = _trackKey(song);
    if (key.isEmpty) return;
    if (_history.isNotEmpty && _trackKey(_history.first) == key) return;
    final updated = <Song>[
      song,
      ..._history.where((item) => _trackKey(item) != key),
    ];
    _history = List<Song>.unmodifiable(
      updated.length > 20 ? updated.sublist(0, 20) : updated,
    );
  }

  void _handlePlayerChanged() {
    if (_disposed || !_fmActive) return;
    final cur = _player.currentSong;
    if (cur == null) return;
    final key = _trackKey(cur);
    if (key.isEmpty) return;

    final activeMode = _playingMode ?? _mode;
    final pool = _activeQueueSongs.isNotEmpty
        ? _activeQueueSongs
        : _poolOf(activeMode);
    final idx = pool.indexWhere((s) => _trackKey(s) == key);
    if (idx < 0) {
      // 用户从其他页面点播了非 FM 队列的普通歌曲，自动退出 FM 盲盒激活态。
      exitFmMode();
      return;
    }

    var changed = false;
    if (_cursorOf(activeMode) != idx) {
      _setCursorOf(activeMode, idx);
      if (_mode == activeMode) {
        changed = true;
      }
    }
    final beforeFirst = _history.isEmpty ? '' : _trackKey(_history.first);
    _recordHistory(cur);
    if (_history.isNotEmpty && _trackKey(_history.first) != beforeFirst) {
      changed = true;
    }
    if (pool.length - idx <= 8 && !_loading) {
      unawaited(loadPool(mode: activeMode, append: true));
    }
    if (changed) {
      _safeNotify();
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _player.removeListener(_handlePlayerChanged);
    if (identical(_byPlayer[_player], this)) {
      _byPlayer[_player] = null;
    }
    if (identical(_shared, this)) {
      _shared = null;
    }
    super.dispose();
  }
}
