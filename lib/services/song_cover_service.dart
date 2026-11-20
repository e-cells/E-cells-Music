import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../controllers/local_music_controller.dart';
import '../controllers/webdav_controller.dart';
import '../models/song.dart';
import 'embedded_picture_parser.dart';
import 'music_api.dart';
import 'webdav_service.dart';

/// 统一歌曲封面解析与缓存服务。
///
/// 专为本地音乐与 WebDAV 音源打造：
/// 1. 优先提取文件内嵌封面（ID3v2 APIC / FLAC PICTURE / MP4 covr / MediaStore）；
/// 2. 无内嵌封面时，自动联网检索匹配高清封面；
/// 3. 全程本地持久化缓存（已解析封面毫秒级秒出，离线可用）。
class SongCoverService {
  SongCoverService({
    MusicApi? api,
    WebDavController? webDavController,
    LocalMusicController? localMusicController,
    http.Client? httpClient,
  })  : _api = api,
        _webDavController = webDavController,
        _localMusicController = localMusicController,
        _httpClient = httpClient ?? http.Client();

  static SongCoverService? _instance;
  static SongCoverService get instance => _instance ??= SongCoverService();

  @visibleForTesting
  static void setMockInstance(SongCoverService service) {
    _instance = service;
  }

  MusicApi? _api;
  WebDavController? _webDavController;
  LocalMusicController? _localMusicController;
  final http.Client _httpClient;
  http.Client? _insecureClient;

  @visibleForTesting
  Directory? debugCacheDir;

  Future<Directory> _getCacheDir() async {
    if (debugCacheDir != null) return debugCacheDir!;
    return getApplicationCacheDirectory();
  }

  static const _channel = MethodChannel('shiyin_music/local_music');
  static const _webdavResolvedCoversKey = 'settings.webdav_resolved_covers';
  static const _localResolvedCoversKey = 'settings.local_music_resolved_covers';

  final Map<String, String> _webdavCovers = {};
  final Map<String, String> _localCovers = {};
  final Set<String> _failedHashes = {};
  final Map<String, Future<String?>> _inFlight = {};

  bool _initialized = false;
  Completer<void>? _initCompleter;

  // 并发控制信号量（最多同时 3 个解析任务）
  static const int _maxConcurrent = 3;
  int _activeCount = 0;
  final List<void Function()> _queue = [];

  void setApi(MusicApi api) {
    _api = api;
  }

  void setWebDavController(WebDavController controller) {
    _webDavController = controller;
  }

  void setLocalMusicController(LocalMusicController controller) {
    _localMusicController = controller;
  }

  http.Client _clientForConfig(WebDavConfig config) {
    if (config.allowSelfSignedCert) {
      return _insecureClient ??= () {
        final ioClient = HttpClient()
          ..badCertificateCallback = (cert, host, port) => true;
        return IOClient(ioClient);
      }();
    }
    return _httpClient;
  }

  /// 初始化并加载本地与 WebDAV 的持久化封面映射。
  Future<void> init() async {
    if (_initialized) return;
    if (_initCompleter != null) return _initCompleter!.future;

    final completer = Completer<void>();
    _initCompleter = completer;

    try {
      final prefs = await SharedPreferences.getInstance();

      // 1. 读取 WebDAV 封面映射
      final rawWebdav = prefs.getString(_webdavResolvedCoversKey);
      if (rawWebdav != null && rawWebdav.isNotEmpty) {
        final map = jsonDecode(rawWebdav) as Map<String, dynamic>;
        for (final entry in map.entries) {
          if (entry.value is String) {
            _webdavCovers[entry.key] = entry.value as String;
          }
        }
      }

      // 2. 读取本地音乐封面映射
      final rawLocal = prefs.getString(_localResolvedCoversKey);
      if (rawLocal != null && rawLocal.isNotEmpty) {
        final map = jsonDecode(rawLocal) as Map<String, dynamic>;
        for (final entry in map.entries) {
          if (entry.value is String) {
            _localCovers[entry.key] = entry.value as String;
          }
        }
      }

      _initialized = true;
      completer.complete();
    } catch (e) {
      debugPrint('[SongCoverService] 初始化封面缓存异常: $e');
      _initialized = true;
      completer.complete();
    }
  }

  /// 同步查询某首歌曲是否已存在已解析的封面缓存。
  String? getCachedCover(Song song) {
    if (song.source == SongSource.webdav) {
      return _webdavCovers[song.hash];
    } else if (song.source == SongSource.local) {
      return _localCovers[song.id] ?? _localCovers[song.hash];
    }
    return null;
  }

  /// 解析单首歌曲的封面：
  /// 1. 检查已有的缓存
  /// 2. 优先提取音频内嵌图片（ID3v2 APIC / FLAC / MP4 / MediaStore）
  /// 3. 无内嵌时联网搜索匹配高清封面
  /// 4. 成功后写入磁盘与 SharedPreferences 持久化并通知 UI 刷新
  Future<String?> resolveCover(
    Song song, {
    WebDavConfig? webDavConfig,
    bool forceRefresh = false,
  }) async {
    await init();

    final isLocal = song.source == SongSource.local;
    final isWebdav = song.source == SongSource.webdav;
    if (!isLocal && !isWebdav) {
      return song.coverUrl;
    }

    final key = isWebdav ? song.hash : song.id;

    // 1. 检查当前已有封面与缓存
    if (!forceRefresh) {
      // 检查当前 song 实体中已有的 coverUrl
      final cur = song.coverUrl;
      if (cur != null && cur.isNotEmpty) {
        if (_isUsableCover(cur)) return cur;
      }

      // 检查持久化映射
      final cached = getCachedCover(song);
      if (cached != null && cached.isNotEmpty) {
        if (_isUsableCover(cached)) {
          _applyCoverToControllers(song, cached);
          return cached;
        }
      }

      // 若之前彻底失败过，短时间内不再重试，避免循环拉取
      if (_failedHashes.contains(key)) {
        return null;
      }
    }

    // 去重并发解析请求
    final existingFuture = _inFlight[key];
    if (existingFuture != null) {
      return existingFuture;
    }

    final completer = Completer<String?>();
    _inFlight[key] = completer.future;

    _scheduleTask(() async {
      try {
        String? resolvedPath;

        // 2. 优先提取音频内嵌图片
        if (isLocal) {
          resolvedPath = await _extractLocalEmbeddedCover(song);
        } else if (isWebdav) {
          final config = webDavConfig ?? _webDavController?.config;
          if (config != null && config.isConfigured) {
            resolvedPath = await _extractWebDavEmbeddedCover(song, config);
          }
          if (_failedHashes.contains(key)) {
            // 已确认远程歌曲失效/删除或严重异常，不进行无意义的网络搜索
            completer.complete(null);
            return;
          }
        }

        // 3. 若无内嵌图片，联网搜索匹配封面
        if (resolvedPath == null || resolvedPath.isEmpty) {
          resolvedPath = await _searchOnlineCover(song);
        }

        if (resolvedPath != null && resolvedPath.isNotEmpty) {
          await _persistCover(song, resolvedPath);
          _applyCoverToControllers(song, resolvedPath);
          completer.complete(resolvedPath);
        } else {
          _failedHashes.add(key);
          completer.complete(null);
        }
      } catch (e) {
        debugPrint('[SongCoverService] 解析歌曲 ${song.title} 封面异常: $e');
        _failedHashes.add(key);
        completer.complete(null);
      } finally {
        _inFlight.remove(key);
      }
    });

    return completer.future;
  }

  /// 批量异步平滑解析一组歌曲的封面（受并发控制）。
  void resolveBatch(
    List<Song> songs, {
    WebDavConfig? webDavConfig,
  }) {
    for (final song in songs) {
      final cur = song.coverUrl;
      if (cur != null && cur.isNotEmpty && _isUsableCover(cur)) {
        continue;
      }
      final key = song.source == SongSource.webdav ? song.hash : song.id;
      if (_failedHashes.contains(key)) continue;
      if (_inFlight.containsKey(key)) continue;

      unawaited(resolveCover(song, webDavConfig: webDavConfig));
    }
  }

  /// 调度并发限制队列
  void _scheduleTask(Future<void> Function() task) {
    if (_activeCount < _maxConcurrent) {
      _activeCount++;
      task().whenComplete(() {
        _activeCount--;
        _pumpQueue();
      });
    } else {
      _queue.add(() {
        _activeCount++;
        task().whenComplete(() {
          _activeCount--;
          _pumpQueue();
        });
      });
    }
  }

  void _pumpQueue() {
    if (_queue.isNotEmpty && _activeCount < _maxConcurrent) {
      final next = _queue.removeAt(0);
      next();
    }
  }

  bool _isUsableCover(String cover) {
    if (cover.startsWith('http://') || cover.startsWith('https://')) {
      return true;
    }
    if (cover.startsWith('content://')) {
      return true;
    }
    final path = cover.startsWith('file://') ? Uri.parse(cover).toFilePath() : cover;
    return File(path).existsSync();
  }

  /// 提取本地音频文件的内嵌封面并落盘
  Future<String?> _extractLocalEmbeddedCover(Song song) async {
    final filePath = song.id;

    // 0. 优先尝试由 LocalMusicController 提取（兼容其缓存与测试 Mock）
    if (_localMusicController != null) {
      try {
        final existing = await _localMusicController!.getOrExtractEmbeddedCover(song);
        if (existing != null && existing.isNotEmpty) {
          return existing;
        }
      } catch (_) {}
    }

    final file = File(filePath);

    try {
      final cacheDir = await _getCacheDir();
      final coverDir = Directory('${cacheDir.path}/embedded_covers');
      if (!await coverDir.exists()) {
        await coverDir.create(recursive: true);
      }
      final hashStr = md5.convert(utf8.encode(filePath)).toString();
      final cachedFile = File('${coverDir.path}/$hashStr.jpg');
      if (await cachedFile.exists() && await cachedFile.length() > 0) {
        return cachedFile.path;
      }

      Uint8List? bytes;

      // 1. 尝试纯 Dart 读取文件前 512KB 解析 ID3/FLAC/M4A 标签
      if (await file.exists()) {
        final length = await file.length();
        final readLen = length < 524288 ? length : 524288;
        final raf = await file.open();
        try {
          final headerBytes = await raf.read(readLen);
          bytes = EmbeddedPictureParser.extractEmbeddedPicture(headerBytes);
        } finally {
          await raf.close();
        }
      }

      // 2. Android 原生 MediaMetadataRetriever 兜底
      if (bytes == null && !kIsWeb && Platform.isAndroid) {
        bytes = await _channel.invokeMethod<Uint8List>('getEmbeddedPicture', {
          'filePath': filePath,
        });

        if (bytes == null && song.coverUrl != null && song.coverUrl!.startsWith('content://')) {
          final albumId = int.tryParse(song.coverUrl!.split('/').last);
          if (albumId != null && albumId > 0) {
            bytes = await _channel.invokeMethod<Uint8List>('getAlbumArt', {
              'albumId': albumId,
              'filePath': filePath,
            });
          }
        }
      }

      // 3. 落盘并返回本地路径
      if (bytes != null && bytes.isNotEmpty) {
        await cachedFile.writeAsBytes(bytes);
        return cachedFile.path;
      }
    } catch (e) {
      debugPrint('[SongCoverService] 提取本地内嵌封面失败 ($filePath): $e');
    }
    return null;
  }

  /// 提取 WebDAV 远程音频文件的内嵌封面并落盘
  Future<String?> _extractWebDavEmbeddedCover(
    Song song,
    WebDavConfig config,
  ) async {
    final remotePath = song.id;
    final base = config.normalizedServerUrl;
    if (base.isEmpty) return null;

    try {
      final cacheDir = await _getCacheDir();
      final coverDir = Directory('${cacheDir.path}/webdav_covers');
      if (!await coverDir.exists()) {
        await coverDir.create(recursive: true);
      }
      final hashStr = md5.convert(utf8.encode(remotePath)).toString();
      final cachedFile = File('${coverDir.path}/$hashStr.jpg');
      if (await cachedFile.exists() && await cachedFile.length() > 0) {
        return cachedFile.path;
      }

      final uri = WebDavService.buildUri(base, remotePath);
      Uint8List? bytes;

      // 1. 发送 HTTP Range 请求读取音频文件前 512KB
      final client = _clientForConfig(config);
      final request = http.Request('GET', uri);
      request.headers.addAll(config.authHeaders);
      request.headers['Range'] = 'bytes=0-524287';

      final streamedResponse = await client.send(request).timeout(
        const Duration(seconds: 8),
      );
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200 || response.statusCode == 206) {
        bytes = EmbeddedPictureParser.extractEmbeddedPicture(response.bodyBytes);
      } else if (response.statusCode == 404 || response.statusCode == 410) {
        // 远程文件在 WebDAV 上已不存在（被删除或移动），标记失败并通知控制器自愈
        debugPrint('[SongCoverService] WebDAV 歌曲已不存在 (HTTP ${response.statusCode}): $remotePath');
        _failedHashes.add(song.hash);
        _webDavController?.handleRemoteSongDeleted(song.hash);
        return null;
      } else {
        // 其他异常状态（如 401 认证失败/403/500 等），不进行平台探测，直接标记失败
        debugPrint('[SongCoverService] WebDAV 请求异常 (HTTP ${response.statusCode}): $remotePath');
        _failedHashes.add(song.hash);
        return null;
      }

      // 2. 仅在 200/206 状态且 Range 解析未中时，Android 端使用原生 MediaMetadataRetriever 补充探测（带 3 秒超时）
      if (bytes == null && !kIsWeb && Platform.isAndroid) {
        try {
          bytes = await _channel.invokeMethod<Uint8List>('getEmbeddedPicture', {
            'filePath': uri.toString(),
            'headers': config.authHeaders,
          }).timeout(const Duration(seconds: 3));
        } catch (_) {}
      }

      // 3. 落盘并返回本地绝对路径
      if (bytes != null && bytes.isNotEmpty) {
        await cachedFile.writeAsBytes(bytes);
        return cachedFile.path;
      }
    } catch (e) {
      debugPrint('[SongCoverService] 提取 WebDAV 内嵌封面失败 ($remotePath): $e');
    }
    return null;
  }

  /// 联网搜索匹配歌曲封面
  Future<String?> _searchOnlineCover(Song song) async {
    final api = _api;
    if (api == null) return null;

    try {
      final cleanTitle = cleanSongTitle(song.title, artist: song.artist).trim();
      final artist = song.artist.trim();
      final isUnknown = artist.isEmpty ||
          artist == '未知艺人' ||
          artist.toLowerCase() == '<unknown>' ||
          artist.toLowerCase() == 'unknown' ||
          artist == '未知';

      final query = isUnknown ? cleanTitle : '$cleanTitle $artist';
      if (query.isEmpty) return null;

      final results = await api.searchSongs(query, pageSize: 5).timeout(
        const Duration(seconds: 8),
      );
      if (results.isEmpty) return null;

      // 智能选取最佳匹配
      Song? best;
      if (song.duration != null && song.duration! > Duration.zero) {
        final targetSec = song.duration!.inSeconds;
        for (final candidate in results) {
          if (candidate.duration != null) {
            final diff = (candidate.duration!.inSeconds - targetSec).abs();
            if (diff <= 4) {
              best = candidate;
              break;
            }
          }
        }
      }
      best ??= results.first;

      final cover = best.coverUrl;
      if (cover != null && cover.isNotEmpty) {
        return cover;
      }
    } catch (e) {
      debugPrint('[SongCoverService] 联网匹配歌曲封面失败 (${song.title}): $e');
    }
    return null;
  }

  /// 持久化封面缓存映射
  Future<void> _persistCover(Song song, String coverPath) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (song.source == SongSource.webdav) {
        _webdavCovers[song.hash] = coverPath;
        await prefs.setString(
          _webdavResolvedCoversKey,
          jsonEncode(_webdavCovers),
        );
      } else if (song.source == SongSource.local) {
        _localCovers[song.id] = coverPath;
        _localCovers[song.hash] = coverPath;
        await prefs.setString(
          _localResolvedCoversKey,
          jsonEncode(_localCovers),
        );
      }
    } catch (e) {
      debugPrint('[SongCoverService] 持久化封面失败: $e');
    }
  }

  /// 同步通知到 LocalMusicController 和 WebDavController
  void _applyCoverToControllers(Song song, String coverPath) {
    if (song.source == SongSource.local) {
      _localMusicController?.updateSongCover(song.id, coverPath);
    } else if (song.source == SongSource.webdav) {
      _webDavController?.updateSongCover(song.hash, coverPath);
    }
  }
}
