import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../models/song.dart';
import '../models/model_parsing.dart';

/// WebDAV 服务器配置信息。
class WebDavConfig {
  const WebDavConfig({
    this.serverUrl = '',
    this.username = '',
    this.password = '',
    this.rootPath = '/',
    this.lastSyncTime,
    this.allowSelfSignedCert = false,
  });

  /// WebDAV 服务器完整地址，例如 `https://dav.jianguoyun.com/dav/` 或 `http://192.168.1.100:5005`。
  final String serverUrl;

  /// 用户名。
  final String username;

  /// 密码或应用授权密码。
  final String password;

  /// 用户选择的主音乐目录，例如 `/` 或 `/Music` 或 `/我的音乐`。
  final String rootPath;

  /// 上次同步时间戳。
  final DateTime? lastSyncTime;

  /// 是否允许局域网或私有自签名 SSL 证书（适用于私有 NAS / 群晖）。
  final bool allowSelfSignedCert;

  bool get isConfigured => serverUrl.trim().isNotEmpty;

  /// 规范化后的服务器基础 URL（确保带协议且末尾无冗余斜杠）。
  String get normalizedServerUrl {
    var raw = serverUrl.trim();
    if (raw.isEmpty) return '';
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'http://$raw';
    }
    while (raw.endsWith('/')) {
      raw = raw.substring(0, raw.length - 1);
    }
    return raw;
  }

  /// 规范化后的主目录路径（确保以 `/` 开头，非根目录时末尾无斜杠）。
  String get normalizedRootPath {
    var path = rootPath.trim();
    if (path.isEmpty || path == '/') return '/';
    if (!path.startsWith('/')) path = '/$path';
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  /// HTTP Basic 认证请求头。
  Map<String, String> get authHeaders {
    if (username.isEmpty && password.isEmpty) {
      return const {};
    }
    final credentials = '$username:$password';
    final token = base64Encode(utf8.encode(credentials));
    return {'Authorization': 'Basic $token'};
  }

  WebDavConfig copyWith({
    String? serverUrl,
    String? username,
    String? password,
    String? rootPath,
    DateTime? lastSyncTime,
    bool? allowSelfSignedCert,
  }) {
    return WebDavConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      rootPath: rootPath ?? this.rootPath,
      lastSyncTime: lastSyncTime ?? this.lastSyncTime,
      allowSelfSignedCert: allowSelfSignedCert ?? this.allowSelfSignedCert,
    );
  }

  Map<String, dynamic> toJson() => {
    'serverUrl': serverUrl,
    'username': username,
    'password': password,
    'rootPath': rootPath,
    'lastSyncTime': lastSyncTime?.toIso8601String(),
    'allowSelfSignedCert': allowSelfSignedCert,
  };

  factory WebDavConfig.fromJson(Map<String, dynamic> json) {
    return WebDavConfig(
      serverUrl: asString(json['serverUrl']) ?? '',
      username: asString(json['username']) ?? '',
      password: asString(json['password']) ?? '',
      rootPath: asString(json['rootPath']) ?? '/',
      lastSyncTime: json['lastSyncTime'] is String
          ? DateTime.tryParse(json['lastSyncTime'] as String)
          : null,
      allowSelfSignedCert: json['allowSelfSignedCert'] == true,
    );
  }
}

/// WebDAV 文件或目录节点。
class WebDavItem {
  const WebDavItem({
    required this.path,
    required this.name,
    required this.isDirectory,
    this.size = 0,
    this.lastModified,
  });

  /// 资源在 WebDAV 上的相对路径（以 `/` 开头，已解码）。
  final String path;

  /// 文件或目录名。
  final String name;

  /// 是否为目录/文件夹。
  final bool isDirectory;

  /// 文件大小（字节）。
  final int size;

  /// 最后修改时间。
  final DateTime? lastModified;
}

/// WebDAV 子文件夹（代表一个按类型分类的歌单）。
class WebDavFolderPlaylist {
  const WebDavFolderPlaylist({
    required this.folderName,
    required this.folderPath,
    required this.songs,
  });

  /// 子文件夹名称，即歌单名称（例如：`华语流行`, `欧美经典`）。
  final String folderName;

  /// 子文件夹完整路径。
  final String folderPath;

  /// 该文件夹下的全部音频歌曲。
  final List<Song> songs;

  int get songCount => songs.length;

  Map<String, dynamic> toJson() => {
    'folderName': folderName,
    'folderPath': folderPath,
    'songs': songs.map((s) => s.toCache()).toList(),
  };

  factory WebDavFolderPlaylist.fromJson(Map<String, dynamic> json) {
    final rawSongs = json['songs'] as List? ?? const [];
    final songs = rawSongs
        .whereType<Map<String, dynamic>>()
        .map((m) => Song.fromCache(m))
        .toList();
    return WebDavFolderPlaylist(
      folderName: asString(json['folderName']) ?? '未知歌单',
      folderPath: asString(json['folderPath']) ?? '',
      songs: songs,
    );
  }
}

/// WebDAV 客户端与服务。
class WebDavService {
  WebDavService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  http.Client? _insecureClient;

  http.Client _clientForConfig(WebDavConfig config) {
    if (config.allowSelfSignedCert) {
      return _insecureClient ??= () {
        final ioClient = HttpClient()
          ..badCertificateCallback = (cert, host, port) => true;
        return IOClient(ioClient);
      }();
    }
    return _client;
  }

  static const _supportedAudioExtensions = {
    '.mp3',
    '.flac',
    '.wav',
    '.m4a',
    '.aac',
    '.ogg',
    '.oga',
    '.opus',
    '.ape',
    '.wma',
    '.dsd',
    '.dff',
    '.dsf',
  };

  /// 测试与 WebDAV 服务器的连通性。
  Future<({bool success, String? error})> testConnection(WebDavConfig config) async {
    if (!config.isConfigured) {
      return (success: false, error: '请先填写 WebDAV 服务器地址');
    }
    try {
      await listItems(config, config.normalizedRootPath);
      return (success: true, error: null);
    } catch (e) {
      debugPrint('[WebDAV] 连接测试失败: $e');
      return (success: false, error: e.toString());
    }
  }

  /// 安全构建请求 URI（自动处理 Base URL 和路径各分段编码）。
  static Uri buildUri(String baseUrl, String path) {
    final baseUri = Uri.parse(baseUrl);
    var cleanPath = path.trim();
    if (!cleanPath.startsWith('/')) cleanPath = '/$cleanPath';

    final pathSegments = cleanPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .map((s) {
          try {
            return Uri.decodeComponent(s);
          } catch (_) {
            return s;
          }
        })
        .toList();

    final allSegments = [
      ...baseUri.pathSegments.where((s) => s.isNotEmpty),
      ...pathSegments,
    ];

    return baseUri.replace(
      pathSegments: allSegments.isEmpty ? null : allSegments,
    );
  }

  /// 列出指定路径下的子项（Depth: 1）。
  Future<List<WebDavItem>> listItems(WebDavConfig config, String path) async {
    final base = config.normalizedServerUrl;
    if (base.isEmpty) {
      throw Exception('WebDAV 服务器地址为空');
    }

    final uri = buildUri(base, path);

    final request = http.Request('PROPFIND', uri);
    request.headers.addAll(config.authHeaders);
    request.headers['Depth'] = '1';
    request.headers['Content-Type'] = 'application/xml; charset="utf-8"';
    request.body = '''<?xml version="1.0" encoding="utf-8" ?>
<D:propfind xmlns:D="DAV:">
  <D:prop>
    <D:displayname/>
    <D:resourcetype/>
    <D:getcontentlength/>
    <D:getlastmodified/>
  </D:prop>
</D:propfind>''';

    final client = _clientForConfig(config);
    final streamedResponse = await client.send(request).timeout(
      const Duration(seconds: 15),
      onTimeout: () => throw Exception('WebDAV 请求超时，请检查网络或服务器地址'),
    );
    final response = await http.Response.fromStream(streamedResponse);

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw Exception('WebDAV 认证失败，请检查用户名或密码');
    }
    if (response.statusCode != 207 && response.statusCode != 200) {
      throw Exception('WebDAV 服务器返回错误状态: ${response.statusCode}');
    }

    final xmlString = utf8.decode(response.bodyBytes, allowMalformed: true);
    return parsePropfindXml(
      xmlString,
      serverBaseUri: Uri.parse(base),
      requestPath: path,
    );
  }

  /// 扫描主目录下的所有子文件夹，生成按子文件夹分类的歌单列表。
  /// 支持多层嵌套子文件夹递归收集，避免歌曲遗漏。
  Future<List<WebDavFolderPlaylist>> scanPlaylists(WebDavConfig config) async {
    final root = config.normalizedRootPath;
    debugPrint('[WebDAV] 开始扫描主目录: $root');

    // 1. 获取主目录下的所有子项
    final rootItems = await listItems(config, root);

    // 2. 区分出子文件夹和主目录下的直接音频文件
    final subFolders = rootItems.where((item) => item.isDirectory).toList();
    final directAudioFiles = rootItems
        .where((item) => !item.isDirectory && isAudioFile(item.name))
        .toList();

    final playlists = <WebDavFolderPlaylist>[];

    // 3. 对每个一级子文件夹，递归扫描并汇总其中的所有音频文件（包含深层子文件夹）
    for (final folder in subFolders) {
      try {
        final songs = await _collectAudioRecursively(
          config,
          folder.path,
          folder.name,
        );
        playlists.add(
          WebDavFolderPlaylist(
            folderName: folder.name,
            folderPath: folder.path,
            songs: songs,
          ),
        );
      } catch (e) {
        debugPrint('[WebDAV] 扫描子文件夹 ${folder.path} 失败: $e');
        // 子文件夹扫描失败时仍添加空歌单结构，方便用户查看
        playlists.add(
          WebDavFolderPlaylist(
            folderName: folder.name,
            folderPath: folder.path,
            songs: const [],
          ),
        );
      }
    }

    // 4. 若主目录下直接放有歌曲，建立一个以主目录名称或「主目录歌曲」的歌单
    if (directAudioFiles.isNotEmpty) {
      final rootName = root == '/' ? '主目录音乐' : (root.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '主目录音乐');
      final songs = directAudioFiles
          .map((item) => buildSongFromItem(item, folderName: rootName))
          .toList();
      playlists.insert(
        0,
        WebDavFolderPlaylist(
          folderName: rootName,
          folderPath: root,
          songs: songs,
        ),
      );
    }

    return playlists;
  }

  /// 递归收集指定目录树下的所有音频文件（最大深度 4 层，避免死循环与性能问题）。
  Future<List<Song>> _collectAudioRecursively(
    WebDavConfig config,
    String dirPath,
    String rootFolderName, {
    int depth = 0,
    int maxDepth = 4,
    Set<String>? visited,
  }) async {
    final visitedSet = visited ?? <String>{};
    if (visitedSet.contains(dirPath) || depth > maxDepth) {
      return const [];
    }
    visitedSet.add(dirPath);

    final songs = <Song>[];
    try {
      final items = await listItems(config, dirPath);
      for (final item in items) {
        if (!item.isDirectory && isAudioFile(item.name)) {
          final song = buildSongFromItem(item, folderName: rootFolderName);
          songs.add(song);
        } else if (item.isDirectory && depth < maxDepth) {
          final subSongs = await _collectAudioRecursively(
            config,
            item.path,
            rootFolderName,
            depth: depth + 1,
            maxDepth: maxDepth,
            visited: visitedSet,
          );
          songs.addAll(subSongs);
        }
      }
    } catch (e) {
      debugPrint('[WebDAV] 递归扫描子目录 $dirPath 失败: $e');
    }
    return songs;
  }

  /// 检查文件名是否为受支持的音频格式。
  static bool isAudioFile(String fileName) {
    final lower = fileName.toLowerCase();
    for (final ext in _supportedAudioExtensions) {
      if (lower.endsWith(ext)) return true;
    }
    return false;
  }

  /// 从 WebDAV 音频文件节点构建应用内统一的 [Song] 实体。
  static Song buildSongFromItem(WebDavItem item, {required String folderName}) {
    final parsed = parseTitleAndArtist(item.name);
    // 使用 webdav: 路径的 MD5 生成稳定唯一的 hash
    final hash = 'webdav_${md5.convert(utf8.encode(item.path)).toString()}';

    return Song(
      id: item.path,
      title: parsed.title,
      rawTitle: item.name,
      artist: parsed.artist,
      hash: hash,
      albumName: folderName,
      source: SongSource.webdav,
    );
  }

  /// 从音频文件名中智能提取纯净歌名与歌手。
  static ({String title, String artist}) parseTitleAndArtist(String fileName) {
    var name = fileName;
    final dotIndex = name.lastIndexOf('.');
    if (dotIndex > 0) {
      name = name.substring(0, dotIndex);
    }
    name = name.trim();

    // 尝试按照 " - " 或 "-" 分隔
    final dashRegex = RegExp(r'\s*[-–—]\s*');
    final parts = name.split(dashRegex);
    if (parts.length >= 2) {
      final first = parts[0].trim();
      final second = parts.sublist(1).join(' - ').trim();
      if (first.isNotEmpty && second.isNotEmpty) {
        return (artist: first, title: second);
      }
    }

    return (title: name.isEmpty ? '未知歌曲' : name, artist: '未知艺人');
  }

  /// 获取音频在 WebDAV 上的直接请求 URL。
  String getAudioStreamUrl(WebDavConfig config, String filePath) {
    final base = config.normalizedServerUrl;
    return buildUri(base, filePath).toString();
  }

  /// 尝试从 WebDAV 服务器获取指定文本文件（如同名 .lrc 歌词）。
  Future<String?> getTextFile(WebDavConfig config, String filePath) async {
    final base = config.normalizedServerUrl;
    if (base.isEmpty) return null;
    try {
      final uri = buildUri(base, filePath);
      final client = _clientForConfig(config);
      final request = http.Request('GET', uri);
      request.headers.addAll(config.authHeaders);
      final streamed = await client.send(request).timeout(
        const Duration(seconds: 4),
      );
      if (streamed.statusCode == 200) {
        final resp = await http.Response.fromStream(streamed);
        return utf8.decode(resp.bodyBytes, allowMalformed: true);
      }
    } catch (_) {}
    return null;
  }

  /// 安全解码 URI 字符串。
  static String safeDecode(String text) {
    try {
      return Uri.decodeFull(text);
    } catch (_) {
      return text;
    }
  }

  /// 解析 WebDAV PROPFIND 返回的 207 Multi-Status XML 响应。
  /// 支持各种 XML 命名空间（`<D:response>`, `<d:response>`, `<response>` 等）。
  static List<WebDavItem> parsePropfindXml(
    String xml, {
    required Uri serverBaseUri,
    required String requestPath,
  }) {
    final items = <WebDavItem>[];

    // 标准化 requestPath 便于判定排除目录自身
    var cleanRequestPath = safeDecode(requestPath).trim();
    if (!cleanRequestPath.startsWith('/')) cleanRequestPath = '/$cleanRequestPath';
    while (cleanRequestPath.length > 1 && cleanRequestPath.endsWith('/')) {
      cleanRequestPath = cleanRequestPath.substring(0, cleanRequestPath.length - 1);
    }

    // 正则提取所有 <response> ... </response> 块
    final responseRegex = RegExp(
      r'<(?:\w+:)?response(?:\s+[^>]*)?>([\s\S]*?)<\/(?:\w+:)?response>',
      caseSensitive: false,
    );

    final hrefRegex = RegExp(
      r'<(?:\w+:)?href(?:\s+[^>]*)?>([^<]+)<\/(?:\w+:)?href>',
      caseSensitive: false,
    );
    final collectionRegex = RegExp(
      r'<(?:\w+:)?collection(?:\s*\/>|\s+[^>]*\/>|\s*>[\s\S]*?<\/(?:\w+:)?collection>)',
      caseSensitive: false,
    );
    final lengthRegex = RegExp(
      r'<(?:\w+:)?getcontentlength(?:\s+[^>]*)?>([^<]+)<\/(?:\w+:)?getcontentlength>',
      caseSensitive: false,
    );
    final displayNameRegex = RegExp(
      r'<(?:\w+:)?displayname(?:\s+[^>]*)?>([^<]+)<\/(?:\w+:)?displayname>',
      caseSensitive: false,
    );
    final lastModifiedRegex = RegExp(
      r'<(?:\w+:)?getlastmodified(?:\s+[^>]*)?>([^<]+)<\/(?:\w+:)?getlastmodified>',
      caseSensitive: false,
    );

    for (final match in responseRegex.allMatches(xml)) {
      final block = match.group(1);
      if (block == null) continue;

      final hrefMatch = hrefRegex.firstMatch(block);
      if (hrefMatch == null) continue;
      var rawHref = hrefMatch.group(1)?.trim() ?? '';
      if (rawHref.isEmpty) continue;

      // 提取相对路径并解码
      var decodedPath = safeDecode(rawHref);
      // 若返回的是全 URL（如 http://server/dav/Music/），则剥除 host 部分
      if (decodedPath.startsWith('http://') || decodedPath.startsWith('https://')) {
        try {
          final uri = Uri.parse(decodedPath);
          decodedPath = uri.path;
        } catch (_) {}
      }

      // 如果服务端带上了 serverUrl 中的前缀路径（如 /dav/Music/），剥离至相对路径
      final serverBasePath = safeDecode(serverBaseUri.path);
      if (serverBasePath.isNotEmpty && serverBasePath != '/') {
        if (decodedPath.startsWith(serverBasePath)) {
          decodedPath = decodedPath.substring(serverBasePath.length);
        }
      }

      if (!decodedPath.startsWith('/')) {
        decodedPath = '/$decodedPath';
      }

      // 标准化路径用于比较排除自己
      var comparePath = decodedPath;
      while (comparePath.length > 1 && comparePath.endsWith('/')) {
        comparePath = comparePath.substring(0, comparePath.length - 1);
      }

      // 排除当前目录自身（首条通常是当前目录）
      if (comparePath.toLowerCase() == cleanRequestPath.toLowerCase()) {
        continue;
      }

      // 判断是否是目录
      final isDir = collectionRegex.hasMatch(block) || decodedPath.endsWith('/');

      // 提取文件名或目录名
      var name = displayNameRegex.firstMatch(block)?.group(1)?.trim();
      if (name == null || name.isEmpty) {
        final parts = decodedPath.split('/').where((s) => s.isNotEmpty).toList();
        name = parts.isNotEmpty ? parts.last : '';
      }

      if (name.isEmpty) continue;

      final lengthStr = lengthRegex.firstMatch(block)?.group(1)?.trim();
      final size = int.tryParse(lengthStr ?? '') ?? 0;

      final lastModStr = lastModifiedRegex.firstMatch(block)?.group(1)?.trim();
      DateTime? lastModified;
      if (lastModStr != null && lastModStr.isNotEmpty) {
        try {
          lastModified = DateTime.tryParse(lastModStr);
        } catch (_) {}
      }

      items.add(
        WebDavItem(
          path: comparePath,
          name: name,
          isDirectory: isDir,
          size: size,
          lastModified: lastModified,
        ),
      );
    }

    return items;
  }
}
