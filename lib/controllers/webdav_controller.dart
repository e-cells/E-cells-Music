import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/playlist.dart';
import '../models/song.dart';
import '../services/song_cover_service.dart';
import '../services/webdav_service.dart';

export '../services/webdav_service.dart'
    show WebDavConfig, WebDavItem, WebDavFolderPlaylist;

class WebDavController extends ChangeNotifier {
  WebDavController({WebDavService? service})
      : _service = service ?? WebDavService() {
    _init();
  }

  final WebDavService _service;

  static const _configKey = 'settings.webdav_config';
  static const _playlistsCacheKey = 'cache.webdav_playlists';
  static const _likedHashesKey = 'settings.webdav_liked_hashes';
  static const _likedSongsKey = 'settings.webdav_liked_songs';
  static const _resolvedCoversKey = 'settings.webdav_resolved_covers';
  Timer? _saveCoversDebounce;

  final Completer<void> _initCompleter = Completer<void>();
  Future<void> get initialized => _initCompleter.future;

  WebDavConfig _config = const WebDavConfig();
  List<WebDavFolderPlaylist> _playlists = [];
  final List<Song> _allSongs = [];
  final Set<String> _likedHashes = {};
  final List<Song> _likedSongs = [];
  final Map<String, String> _resolvedCovers = {};

  bool _isInitialized = false;
  bool _isSyncing = false;
  String? _syncError;
  Future<void>? _runningSync;

  WebDavConfig get config => _config;
  bool get isConfigured => _config.isConfigured;
  List<WebDavFolderPlaylist> get playlists => List.unmodifiable(_playlists);
  List<Song> get allSongs => List.unmodifiable(_allSongs);
  bool get isInitialized => _isInitialized;
  bool get isSyncing => _isSyncing;
  String? get syncError => _syncError;
  List<Song> get likedSongs => List.unmodifiable(_likedSongs);

  /// 当前是否喜欢某首歌曲（专为 WebDAV 音源设计）。
  bool isLiked(Song song) {
    return _likedHashes.contains(song.hash);
  }

  @visibleForTesting
  void setPlaylistsForTesting(List<WebDavFolderPlaylist> playlists) {
    _playlists = List.of(playlists);
    _rebuildSongIndex();
  }

  /// 切换 WebDAV 歌曲的收藏状态（本地安全持久化，无需酷狗云端接口）。
  Future<void> toggleLike(Song song) async {
    final hash = song.hash;
    if (hash.isEmpty) return;

    if (_likedHashes.contains(hash)) {
      _likedHashes.remove(hash);
      _likedSongs.removeWhere((s) => s.hash == hash);
    } else {
      _likedHashes.add(hash);
      _likedSongs.removeWhere((s) => s.hash == hash);
      _likedSongs.insert(0, song);
    }
    notifyListeners();
    await _persistLikedState();
  }

  /// 批量添加歌曲到收藏（去重）。
  Future<void> addLikedSongs(List<Song> songs) async {
    var changed = false;
    for (final song in songs) {
      final hash = song.hash;
      if (hash.isEmpty) continue;
      if (!_likedHashes.contains(hash)) {
        _likedHashes.add(hash);
        _likedSongs.removeWhere((s) => s.hash == hash);
        _likedSongs.insert(0, song);
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      await _persistLikedState();
    }
  }

  /// 批量从收藏中移除歌曲。
  Future<void> removeLikedSongs(List<Song> songs) async {
    var changed = false;
    for (final song in songs) {
      final hash = song.hash;
      if (hash.isEmpty) continue;
      if (_likedHashes.contains(hash)) {
        _likedHashes.remove(hash);
        _likedSongs.removeWhere((s) => s.hash == hash);
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      await _persistLikedState();
    }
  }

  /// 将子文件夹自动生成的歌单转换为标准的 [PlaylistSummary] 列表。
  List<PlaylistSummary> get asPlaylistSummaries {
    return _playlists.map((folder) {
      return PlaylistSummary(
        id: 'webdav:${folder.folderPath}',
        title: folder.folderName,
        songCount: folder.songs.length,
        type: 0,
        source: 1,
      );
    }).toList();
  }

  @override
  void dispose() {
    _saveCoversDebounce?.cancel();
    _saveCoversDebounce = null;
    super.dispose();
  }

  /// 初始化：加载本地持久化配置与缓存。
  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // 0. 加载已解析的封面映射
      await _loadResolvedCovers(prefs);

      // 1. 加载配置
      final rawConfig = prefs.getString(_configKey);
      if (rawConfig != null && rawConfig.isNotEmpty) {
        try {
          _config = WebDavConfig.fromJson(
            jsonDecode(rawConfig) as Map<String, dynamic>,
          );
        } catch (e) {
          debugPrint('[WebDAV] 解析配置异常: $e');
        }
      }

      // 2. 加载歌单缓存（实现离线与极速加载）
      final rawCache = prefs.getString(_playlistsCacheKey);
      if (rawCache != null && rawCache.isNotEmpty) {
        try {
          final list = jsonDecode(rawCache) as List;
          _playlists = list
              .whereType<Map<String, dynamic>>()
              .map((m) => WebDavFolderPlaylist.fromJson(m))
              .toList();
          _rebuildSongIndex();
        } catch (e) {
          debugPrint('[WebDAV] 解析歌单缓存异常: $e');
        }
      }

      // 3. 加载本地收藏的 WebDAV 歌曲
      final storedHashes = prefs.getStringList(_likedHashesKey) ?? const [];
      _likedHashes.addAll(storedHashes);

      final rawLiked = prefs.getString(_likedSongsKey);
      if (rawLiked != null && rawLiked.isNotEmpty) {
        try {
          final list = jsonDecode(rawLiked) as List;
          _likedSongs.clear();
          for (final m in list.whereType<Map<String, dynamic>>()) {
            var song = Song.fromCache(m);
            final cachedCover = _resolvedCovers[song.hash];
            if (cachedCover != null && cachedCover.isNotEmpty) {
              song = song.copyWith(coverUrl: cachedCover);
            }
            _likedSongs.add(song);
          }
        } catch (e) {
          debugPrint('[WebDAV] 解析收藏歌曲异常: $e');
        }
      }

      _isInitialized = true;
      notifyListeners();

      // 如果已配置且从没有扫描过，自动进行首次同步
      if (_config.isConfigured && _playlists.isEmpty) {
        unawaited(sync());
      }
    } catch (e) {
      debugPrint('[WebDAV] 初始化失败: $e');
      _isInitialized = true;
      notifyListeners();
    } finally {
      if (!_initCompleter.isCompleted) {
        _initCompleter.complete();
      }
    }
  }

  /// 更新并保存配置。
  Future<void> updateConfig(WebDavConfig newConfig, {bool triggerSync = false}) async {
    if (!_isInitialized) {
      await _initCompleter.future;
    }
    _config = newConfig;
    notifyListeners();
    await _persistConfig();
    if (triggerSync && _config.isConfigured) {
      await sync();
    }
  }

  /// 修改并更新主目录，同时触发重新扫描。
  Future<void> setRootPath(String newRoot) async {
    final updated = _config.copyWith(rootPath: newRoot);
    await updateConfig(updated, triggerSync: true);
  }

  /// 测试服务器连接。
  Future<({bool success, String? error})> testConnection([WebDavConfig? customConfig]) {
    return _service.testConnection(customConfig ?? _config);
  }

  /// 列出指定目录下的直接子目录（用于选择主目录）。
  Future<List<WebDavItem>> listDirectories(String path, [WebDavConfig? customConfig]) async {
    final targetConfig = customConfig ?? _config;
    final items = await _service.listItems(targetConfig, path);
    return items.where((item) => item.isDirectory).toList();
  }

  /// 扫描 WebDAV 主目录下的所有子文件夹，自动添加为歌单。
  Future<void> sync() async {
    if (!_isInitialized) {
      await _initCompleter.future;
    }
    if (_runningSync != null) {
      await _runningSync;
      return;
    }
    final task = _performSync();
    _runningSync = task;
    try {
      await task;
    } finally {
      _runningSync = null;
    }
  }

  Future<void> _performSync() async {
    if (!_config.isConfigured) {
      _syncError = '未配置 WebDAV 服务器';
      notifyListeners();
      return;
    }

    _isSyncing = true;
    _syncError = null;
    notifyListeners();

    try {
      final playlists = await _service.scanPlaylists(_config);
      _playlists = playlists;
      _rebuildSongIndex();

      _config = _config.copyWith(lastSyncTime: DateTime.now());
      await _persistConfig();
      await _persistPlaylistsCache();
      prefetchCovers(maxCount: 30);
      debugPrint('[WebDAV] 同步完成，共找到 ${_playlists.length} 个分类歌单，${_allSongs.length} 首歌曲');
    } catch (e) {
      debugPrint('[WebDAV] 同步失败: $e');
      _syncError = e.toString();
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// 获取音频播放链接。
  String getSongStreamUrl(Song song) {
    return _service.getAudioStreamUrl(_config, song.id);
  }

  /// 获取音频播放所需的认证请求头（Basic Auth）。
  Map<String, String> get authHeaders => _config.authHeaders;

  /// 尝试获取 WebDAV 上的文本文件（如同名 .lrc 歌词）。
  Future<String?> getTextFile(String filePath) {
    return _service.getTextFile(_config, filePath);
  }

  /// 检查 WebDAV 曲库中是否存在匹配的歌曲。
  bool hasMatchingSong(Song kugouSong) => findMatchingSong(kugouSong) != null;

  /// 搜索 WebDAV 曲库中的歌曲（按歌名、歌手、文件名、所在文件夹模糊匹配）。
  List<Song> searchSongs(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty || _allSongs.isEmpty) return const [];
    final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (terms.isEmpty) return const [];

    return _allSongs.where((song) {
      final title = song.title.toLowerCase();
      final artist = song.artist.toLowerCase();
      final rawTitle = (song.rawTitle ?? '').toLowerCase();
      final album = (song.albumName ?? '').toLowerCase();
      final path = song.id.toLowerCase();

      return terms.every((term) =>
          title.contains(term) ||
          artist.contains(term) ||
          rawTitle.contains(term) ||
          album.contains(term) ||
          path.contains(term));
    }).toList();
  }

  /// 在 WebDAV 曲库中检索匹配酷狗下架/不可播的歌曲。
  /// 用于无缝无感替补播放，避免因版权下架无法收听。
  Song? findMatchingSong(Song kugouSong) {
    if (_allSongs.isEmpty) return null;

    final targetTitle = _normalizeString(kugouSong.title);
    final targetArtist = _normalizeString(kugouSong.artist);

    // 0. 快速 O(1) 索引查验
    final exactCached = _exactMatchIndex['$targetTitle::$targetArtist'];
    if (exactCached != null) return exactCached;

    // 1. 精确匹配：歌名 + 歌手完全一致
    for (final song in _allSongs) {
      final sTitle = _normalizeString(song.title);
      final sArtist = _normalizeString(song.artist);
      if (sTitle == targetTitle && sArtist == targetArtist) {
        return song;
      }
    }

    // 2. 歌名一致，且歌手包含或互为子串（例如 "周杰伦" 与 "周杰伦/方文山"）
    for (final song in _allSongs) {
      final sTitle = _normalizeString(song.title);
      final sArtist = _normalizeString(song.artist);
      if (sTitle == targetTitle) {
        if (sArtist.contains(targetArtist) || targetArtist.contains(sArtist)) {
          return song;
        }
      }
    }

    // 3. 歌名快速索引回退（忽略歌手，应对本地文件歌手为"未知艺人"或单曲）
    final titleCached = _titleMatchIndex[targetTitle];
    if (titleCached != null) return titleCached;

    // 4. rawTitle 匹配（处理包含 Live/伴奏等后缀）
    final targetRaw = _normalizeString(kugouSong.rawTitle ?? kugouSong.title);
    for (final song in _allSongs) {
      final sRaw = _normalizeString(song.rawTitle ?? song.title);
      if (sRaw == targetRaw) {
        return song;
      }
    }

    return null;
  }

  final Map<String, Song> _exactMatchIndex = {};
  final Map<String, Song> _titleMatchIndex = {};

  Future<void> _loadResolvedCovers(SharedPreferences prefs) async {
    try {
      final raw = prefs.getString(_resolvedCoversKey);
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        for (final entry in map.entries) {
          if (entry.value is String) {
            _resolvedCovers[entry.key] = entry.value as String;
          }
        }
      }
    } catch (e) {
      debugPrint('[WebDAV] 加载封面缓存异常: $e');
    }
  }

  void _scheduleSaveResolvedCovers() {
    _saveCoversDebounce?.cancel();
    _saveCoversDebounce = Timer(const Duration(milliseconds: 800), () async {
      _saveCoversDebounce = null;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_resolvedCoversKey, jsonEncode(_resolvedCovers));
      } catch (e) {
        debugPrint('[WebDAV] 持久化封面缓存异常: $e');
      }
    });
  }

  /// 获取某首 WebDAV 歌曲已解析的封面路径。
  String? getResolvedCover(String hash) => _resolvedCovers[hash];

  /// 更新 WebDAV 歌曲的封面路径（内嵌提取或联网匹配成功后回调）。
  void updateSongCover(String hash, String coverUrl) {
    if (coverUrl.isEmpty) return;
    _resolvedCovers[hash] = coverUrl;
    _scheduleSaveResolvedCovers();

    var changed = false;

    // 1. 更新歌单列表内的对应歌曲
    for (var i = 0; i < _playlists.length; i++) {
      final folder = _playlists[i];
      var folderChanged = false;
      final updatedSongs = <Song>[];
      for (final s in folder.songs) {
        if (s.hash == hash) {
          if (s.coverUrl != coverUrl) {
            changed = true;
            folderChanged = true;
          }
          updatedSongs.add(s.copyWith(coverUrl: coverUrl));
        } else {
          updatedSongs.add(s);
        }
      }
      if (folderChanged) {
        _playlists[i] = WebDavFolderPlaylist(
          folderName: folder.folderName,
          folderPath: folder.folderPath,
          songs: updatedSongs,
        );
      }
    }

    // 2. 更新全部歌曲索引
    for (var i = 0; i < _allSongs.length; i++) {
      if (_allSongs[i].hash == hash) {
        _allSongs[i] = _allSongs[i].copyWith(coverUrl: coverUrl);
      }
    }

    // 3. 更新我喜欢列表内的 WebDAV 歌曲
    for (var i = 0; i < _likedSongs.length; i++) {
      if (_likedSongs[i].hash == hash) {
        _likedSongs[i] = _likedSongs[i].copyWith(coverUrl: coverUrl);
        changed = true;
      }
    }

    if (changed) {
      notifyListeners();
    }
  }

  void _rebuildSongIndex() {
    _allSongs.clear();
    _exactMatchIndex.clear();
    _titleMatchIndex.clear();
    for (var fIdx = 0; fIdx < _playlists.length; fIdx++) {
      final folder = _playlists[fIdx];
      var folderChanged = false;
      final updatedSongs = <Song>[];
      for (var sIdx = 0; sIdx < folder.songs.length; sIdx++) {
        var song = folder.songs[sIdx];
        final cachedCover = _resolvedCovers[song.hash];
        if (cachedCover != null && cachedCover.isNotEmpty && song.coverUrl != cachedCover) {
          song = song.copyWith(coverUrl: cachedCover);
          folderChanged = true;
        }
        updatedSongs.add(song);
        _allSongs.add(song);
        final t = _normalizeString(song.title);
        final a = _normalizeString(song.artist);
        _exactMatchIndex['$t::$a'] = song;
        _titleMatchIndex[t] ??= song;
      }
      if (folderChanged) {
        _playlists[fIdx] = WebDavFolderPlaylist(
          folderName: folder.folderName,
          folderPath: folder.folderPath,
          songs: updatedSongs,
        );
      }
    }
    // 同步扫描后，若曲库非空，自动校验并清理已在服务器端被删除的收藏歌曲
    _syncLikedSongsWithScannedCatalog();
  }

  /// 校验收藏列表与当前扫描到的 WebDAV 曲库一致性。
  /// 若曲库非空，且某些已收藏的 WebDAV 歌曲在服务器上已被删除或移走，自动从收藏中清理，防止失效堆积与卡死。
  void _syncLikedSongsWithScannedCatalog() {
    if (_allSongs.isEmpty || _likedSongs.isEmpty) return;

    final existingHashes = _allSongs.map((s) => s.hash).toSet();
    final beforeLen = _likedSongs.length;

    _likedSongs.removeWhere((song) => !existingHashes.contains(song.hash));
    _likedHashes.removeWhere((hash) => !existingHashes.contains(hash));

    if (_likedSongs.length != beforeLen) {
      debugPrint('[WebDAV] 检测到 WebDAV 歌曲变动，已自动清理 ${beforeLen - _likedSongs.length} 首已删除歌曲的收藏');
      unawaited(_persistLikedState());
    }
  }

  /// 运行时感知到远程 WebDAV 歌曲不存在（404/删除）时的自愈清理。
  void handleRemoteSongDeleted(String hash) {
    if (hash.isEmpty) return;
    var changed = false;
    if (_likedHashes.contains(hash)) {
      _likedHashes.remove(hash);
      changed = true;
    }
    final beforeLikedLen = _likedSongs.length;
    _likedSongs.removeWhere((s) => s.hash == hash);
    if (_likedSongs.length != beforeLikedLen) {
      changed = true;
    }

    final beforeAllLen = _allSongs.length;
    _allSongs.removeWhere((s) => s.hash == hash);
    if (_allSongs.length != beforeAllLen) {
      changed = true;
    }

    for (var i = 0; i < _playlists.length; i++) {
      final p = _playlists[i];
      if (p.songs.any((s) => s.hash == hash)) {
        _playlists[i] = WebDavFolderPlaylist(
          folderName: p.folderName,
          folderPath: p.folderPath,
          songs: p.songs.where((s) => s.hash != hash).toList(),
        );
        changed = true;
      }
    }

    if (changed) {
      debugPrint('[WebDAV] 歌曲 $hash 在远程已失效/删除，已自动清理并刷新');
      unawaited(_persistLikedState());
      unawaited(_persistPlaylistsCache());
      notifyListeners();
    }
  }

  String _normalizeString(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp(r'[（(].*?[)）]'), '') // 去除括号内容
        .replaceAll(RegExp(r'[,，、/\\-]'), '');
  }

  /// 为指定文件夹歌单异步平滑解析封面（优先内嵌，无内嵌联网搜索，支持缓存）。
  void prefetchFolderCovers(WebDavFolderPlaylist folder) {
    final targets = folder.songs
        .where((s) => s.coverUrl == null || s.coverUrl!.isEmpty)
        .toList();
    if (targets.isNotEmpty) {
      SongCoverService.instance.resolveBatch(targets, webDavConfig: _config);
    }
  }

  /// 为曲库中的前批歌曲预热封面解析。
  void prefetchCovers({int maxCount = 40}) {
    final targets = _allSongs
        .where((s) => s.coverUrl == null || s.coverUrl!.isEmpty)
        .take(maxCount)
        .toList();
    if (targets.isNotEmpty) {
      SongCoverService.instance.resolveBatch(targets, webDavConfig: _config);
    }
  }

  Future<void> _persistConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_configKey, jsonEncode(_config.toJson()));
    } catch (e) {
      debugPrint('[WebDAV] 保存配置异常: $e');
    }
  }

  Future<void> _persistPlaylistsCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _playlists.map((p) => p.toJson()).toList();
      await prefs.setString(_playlistsCacheKey, jsonEncode(list));
    } catch (e) {
      debugPrint('[WebDAV] 保存歌单缓存异常: $e');
    }
  }

  Future<void> _persistLikedState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_likedHashesKey, _likedHashes.toList());
      final list = _likedSongs.map((s) => s.toCache()).toList();
      await prefs.setString(_likedSongsKey, jsonEncode(list));
    } catch (e) {
      debugPrint('[WebDAV] 保存收藏异常: $e');
    }
  }
}
