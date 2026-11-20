import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:shiyin_music/controllers/webdav_controller.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/webdav_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebDavConfig 测试', () {
    test('normalizedServerUrl 规范化协议与尾斜杠', () {
      const config1 = WebDavConfig(serverUrl: '192.168.1.100:5005///');
      expect(config1.normalizedServerUrl, 'http://192.168.1.100:5005');

      const config2 = WebDavConfig(serverUrl: 'https://dav.jianguoyun.com/dav/');
      expect(config2.normalizedServerUrl, 'https://dav.jianguoyun.com/dav');
    });

    test('normalizedRootPath 规范化根路径与子路径', () {
      const config1 = WebDavConfig(rootPath: '');
      expect(config1.normalizedRootPath, '/');

      const config2 = WebDavConfig(rootPath: 'Music/Pop///');
      expect(config2.normalizedRootPath, '/Music/Pop');
    });

    test('authHeaders 正确生成 Basic Auth Header', () {
      const config = WebDavConfig(username: 'test_user', password: 'secret_password');
      final headers = config.authHeaders;
      final expectedToken = base64Encode(utf8.encode('test_user:secret_password'));
      expect(headers['Authorization'], 'Basic $expectedToken');
    });

    test('JSON 序列化与反序列化完整保持', () {
      final now = DateTime.now();
      final config = WebDavConfig(
        serverUrl: 'http://nas:5005',
        username: 'admin',
        password: 'pwd',
        rootPath: '/Music',
        lastSyncTime: now,
      );
      final json = config.toJson();
      final restored = WebDavConfig.fromJson(json);

      expect(restored.serverUrl, config.serverUrl);
      expect(restored.username, config.username);
      expect(restored.password, config.password);
      expect(restored.rootPath, config.rootPath);
      expect(restored.lastSyncTime?.millisecondsSinceEpoch, now.millisecondsSinceEpoch);
    });
  });

  group('WebDavService 解析测试', () {
    test('parseTitleAndArtist 智能切分歌手与歌名', () {
      final r1 = WebDavService.parseTitleAndArtist('周杰伦 - 晴天.flac');
      expect(r1.artist, '周杰伦');
      expect(r1.title, '晴天');

      final r2 = WebDavService.parseTitleAndArtist('林俊杰-江南.mp3');
      expect(r2.artist, '林俊杰');
      expect(r2.title, '江南');

      final r3 = WebDavService.parseTitleAndArtist('卡农 D大调.wav');
      expect(r3.artist, '未知艺人');
      expect(r3.title, '卡农 D大调');
    });

    test('isAudioFile 识别受支持格式', () {
      expect(WebDavService.isAudioFile('test.mp3'), isTrue);
      expect(WebDavService.isAudioFile('test.flac'), isTrue);
      expect(WebDavService.isAudioFile('test.wav'), isTrue);
      expect(WebDavService.isAudioFile('test.m4a'), isTrue);
      expect(WebDavService.isAudioFile('test.ape'), isTrue);
      expect(WebDavService.isAudioFile('test.txt'), isFalse);
      expect(WebDavService.isAudioFile('cover.jpg'), isFalse);
    });

    test('parsePropfindXml 正确解析 Multi-Status 并排除自身', () {
      const mockXml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/Music/</D:href>
    <D:propstat>
      <D:prop>
        <D:resourcetype><D:collection/></D:resourcetype>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/Music/%E5%8D%8E%E8%AF%AD%E6%B5%81%E8%A1%8C/</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>华语流行</D:displayname>
        <D:resourcetype><D:collection/></D:resourcetype>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/Music/%E5%91%A8%E6%9D%B0%E4%BC%A6%20-%20%E6%99%B4%E5%A4%A9.flac</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>周杰伦 - 晴天.flac</D:displayname>
        <D:resourcetype/>
        <D:getcontentlength>32450120</D:getcontentlength>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';

      final items = WebDavService.parsePropfindXml(
        mockXml,
        serverBaseUri: Uri.parse('http://192.168.1.5:5005'),
        requestPath: '/Music',
      );

      // 第一条 /Music/ 自身被排除，剩余 2 项
      expect(items.length, 2);

      // 子文件夹项
      expect(items[0].isDirectory, isTrue);
      expect(items[0].name, '华语流行');
      expect(items[0].path, '/Music/华语流行');

      // 音频文件项
      expect(items[1].isDirectory, isFalse);
      expect(items[1].name, '周杰伦 - 晴天.flac');
      expect(items[1].path, '/Music/周杰伦 - 晴天.flac');
      expect(items[1].size, 32450120);

      // 构建 Song
      final song = WebDavService.buildSongFromItem(items[1], folderName: '主目录音乐');
      expect(song.source, SongSource.webdav);
      expect(song.title, '晴天');
      expect(song.artist, '周杰伦');
      expect(song.hash.startsWith('webdav_'), isTrue);
    });
  });

  group('WebDavController 测试', () {
    late WebDavController controller;
    late MockClient mockClient;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      mockClient = MockClient((request) async {
        if (request.method == 'PROPFIND') {
          final path = Uri.decodeComponent(request.url.path);
          if (path == '/Music' || path == '/Music/') {
            return http.Response.bytes(
              utf8.encode('''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/Music/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
  </D:response>
  <D:response>
    <D:href>/Music/%E7%B2%A4%E8%AF%AD%E7%BB%8F%E5%85%B8/</D:href>
    <D:propstat><D:prop><D:displayname>粤语经典</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
  </D:response>
  <D:response>
    <D:href>/Music/%E6%91%87%E6%BB%9A%E9%87%91%E6%9B%B2/</D:href>
    <D:propstat><D:prop><D:displayname>摇滚金曲</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
  </D:response>
</D:multistatus>'''),
              207,
            );
          } else if (path.contains('粤语经典')) {
            return http.Response.bytes(
              utf8.encode('''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response><D:href>$path</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
  <D:response>
    <D:href>/Music/%E7%B2%A4%E8%AF%AD%E7%BB%8F%E5%85%B8/%E9%99%88%E5%A5%95%E8%BF%85%20-%20%E5%8D%81%E5%B9%B4.mp3</D:href>
    <D:propstat><D:prop><D:displayname>陈奕迅 - 十年.mp3</D:displayname><D:resourcetype/></D:prop></D:propstat>
  </D:response>
</D:multistatus>'''),
              207,
            );
          } else if (path.contains('摇滚金曲')) {
            return http.Response.bytes(
              utf8.encode('''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response><D:href>$path</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
  <D:response>
    <D:href>/Music/%E6%91%87%E6%BB%9A%E9%87%91%E6%9B%B2/Beyond%20-%20%E6%B5%B7%E9%97%9A%E5%A4%A9%E7%A9%BA.flac</D:href>
    <D:propstat><D:prop><D:displayname>Beyond - 海阔天空.flac</D:displayname><D:resourcetype/></D:prop></D:propstat>
  </D:response>
</D:multistatus>'''),
              207,
            );
          }
        }
        return http.Response('Not Found', 404);
      });

      final service = WebDavService(client: mockClient);
      controller = WebDavController(service: service);
    });

    test('扫描主目录并自动将子文件夹映射为歌单', () async {
      await controller.updateConfig(
        const WebDavConfig(
          serverUrl: 'http://test-server:5005',
          rootPath: '/Music',
        ),
      );

      await controller.sync();

      expect(controller.isSyncing, isFalse);
      expect(controller.syncError, isNull);
      expect(controller.playlists.length, 2);

      final p1 = controller.playlists[0];
      expect(p1.folderName, '粤语经典');
      expect(p1.songs.length, 1);
      expect(p1.songs.first.title, '十年');
      expect(p1.songs.first.artist, '陈奕迅');
      expect(p1.songs.first.source, SongSource.webdav);

      final p2 = controller.playlists[1];
      expect(p2.folderName, '摇滚金曲');
      expect(p2.songs.length, 1);
      expect(p2.songs.first.title, '海阔天空');
      expect(p2.songs.first.artist, 'Beyond');

      // 转换为 PlaylistSummary
      final summaries = controller.asPlaylistSummaries;
      expect(summaries.length, 2);
      expect(summaries[0].title, '粤语经典');
      expect(summaries[0].songCount, 1);
      expect(summaries[1].title, '摇滚金曲');
      expect(summaries[1].songCount, 1);
    });

    test('findMatchingSong 成功为酷狗下架歌曲匹配 WebDAV 音源', () async {
      await controller.updateConfig(
        const WebDavConfig(
          serverUrl: 'http://test-server:5005',
          rootPath: '/Music',
        ),
      );
      await controller.sync();

      // 模拟酷狗歌曲（例如已下架的“海阔天空 - Beyond”）
      const kugouSong = Song(
        id: 'kugou_12345',
        title: '海阔天空',
        artist: 'Beyond',
        hash: 'abc123kugou',
      );

      final match = controller.findMatchingSong(kugouSong);
      expect(match, isNotNull);
      expect(match!.title, '海阔天空');
      expect(match.artist, 'Beyond');
      expect(match.source, SongSource.webdav);

      // 生成可播放直链
      final streamUrl = controller.getSongStreamUrl(match);
      expect(
        streamUrl,
        'http://test-server:5005/Music/%E6%91%87%E6%BB%9A%E9%87%91%E6%9B%B2/Beyond%20-%20%E6%B5%B7%E9%97%9A%E5%A4%A9%E7%A9%BA.flac',
      );
    });

    test('WebDAV 歌曲收藏与取消收藏', () async {
      const song = Song(
        id: '/Music/test.mp3',
        title: '测试歌曲',
        artist: '测试歌手',
        hash: 'webdav_test123',
        source: SongSource.webdav,
      );

      expect(controller.isLiked(song), isFalse);

      await controller.toggleLike(song);
      expect(controller.isLiked(song), isTrue);
      expect(controller.likedSongs.length, 1);

      await controller.toggleLike(song);
      expect(controller.isLiked(song), isFalse);
      expect(controller.likedSongs.isEmpty, isTrue);
    });

    test('曲库同步自动感知歌曲删除并清理收藏', () async {
      await controller.updateConfig(
        const WebDavConfig(
          serverUrl: 'http://test-server:5005',
          rootPath: '/Music',
        ),
      );
      await controller.sync();

      // 先把曲库中的歌曲加入收藏
      final existingSong = controller.playlists.first.songs.first;
      await controller.addLikedSongs([existingSong]);
      expect(controller.isLiked(existingSong), isTrue);

      // 手动加入一首已被删除的歌曲
      const deletedSong = Song(
        id: '/Music/deleted.mp3',
        title: '已删除歌曲',
        artist: '未知',
        hash: 'deleted_hash_999',
        source: SongSource.webdav,
      );
      await controller.addLikedSongs([deletedSong]);
      expect(controller.likedSongs.length, 2);

      // 重新执行 sync()（mock 数据中只有两首歌曲，没有 deletedSong）
      await controller.sync();

      // 验证失效歌曲已被自动清理，有效歌曲保留
      expect(controller.isLiked(deletedSong), isFalse);
      expect(controller.isLiked(existingSong), isTrue);
      expect(controller.likedSongs.length, 1);
      expect(controller.likedSongs.first.hash, existingSong.hash);
    });

    test('handleRemoteSongDeleted 运行时自愈清理失效歌曲', () async {
      const song = Song(
        id: '/Music/missing.mp3',
        title: '丢失歌曲',
        artist: '未知',
        hash: 'missing_hash_404',
        source: SongSource.webdav,
      );
      await controller.addLikedSongs([song]);
      expect(controller.isLiked(song), isTrue);

      // 触发运行时 404 自愈清理
      controller.handleRemoteSongDeleted(song.hash);

      expect(controller.isLiked(song), isFalse);
      expect(controller.likedSongs.any((s) => s.hash == song.hash), isFalse);
    });
  });
}
