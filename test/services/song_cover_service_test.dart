import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/local_music_controller.dart';
import 'package:shiyin_music/controllers/webdav_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/song_cover_service.dart';

class _FakeMusicApi extends Fake implements MusicApi {
  List<Song> searchResult = [];
  String? lastSearchKeyword;

  @override
  Future<List<Song>> searchSongs(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    lastSearchKeyword = keywords;
    return searchResult;
  }
}

class _FakeWebDavController extends Fake implements WebDavController {
  String? lastUpdatedHash;
  String? lastUpdatedCoverUrl;
  final Map<String, String> covers = {};

  @override
  WebDavConfig get config => const WebDavConfig(
        serverUrl: 'http://127.0.0.1:5005',
        username: 'user',
        password: 'pwd',
      );

  @override
  void updateSongCover(String hash, String coverUrl) {
    lastUpdatedHash = hash;
    lastUpdatedCoverUrl = coverUrl;
    covers[hash] = coverUrl;
  }

  @override
  String? getResolvedCover(String hash) => covers[hash];
}

class _FakeLocalMusicController extends Fake implements LocalMusicController {
  String? mockEmbeddedCover;
  String? lastUpdatedSongId;
  String? lastUpdatedCoverUrl;

  @override
  Future<String?> getOrExtractEmbeddedCover(Song song) async {
    return mockEmbeddedCover;
  }

  @override
  void updateSongCover(String songId, String coverUrl) {
    lastUpdatedSongId = songId;
    lastUpdatedCoverUrl = coverUrl;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeMusicApi api;
  late _FakeWebDavController webDav;
  late _FakeLocalMusicController localMusic;
  late SongCoverService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _FakeMusicApi();
    webDav = _FakeWebDavController();
    localMusic = _FakeLocalMusicController();

    // Mock HTTP client 返回包含 ID3v2 封面的音频头部（Range 请求）
    final mockHttpClient = MockClient((request) async {
      if (request.url.path.endsWith('has_embedded.mp3')) {
        // 构造一个包含 APIC JPEG 的假音频前部
        final jpegBytes = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46];
        final apicFrameData = [
          0x00,
          ...ascii.encode('image/jpeg'), 0x00,
          0x03,
          ...ascii.encode('cover'), 0x00,
          ...jpegBytes,
        ];
        final frameSize = apicFrameData.length;
        final frameHeader = [
          ...ascii.encode('APIC'),
          (frameSize >> 24) & 0xFF,
          (frameSize >> 16) & 0xFF,
          (frameSize >> 8) & 0xFF,
          frameSize & 0xFF,
          0x00, 0x00,
        ];
        final totalTagSize = frameHeader.length + frameSize;
        final id3Header = [
          0x49, 0x44, 0x33,
          0x03, 0x00,
          0x00,
          (totalTagSize >> 21) & 0x7F,
          (totalTagSize >> 14) & 0x7F,
          (totalTagSize >> 7) & 0x7F,
          totalTagSize & 0x7F,
        ];
        return http.Response.bytes(
          [...id3Header, ...frameHeader, ...apicFrameData],
          206,
        );
      } else {
        // 没有内嵌封面的普通数据
        return http.Response.bytes(List<int>.filled(128, 0), 206);
      }
    });

    final tempDir = Directory.systemTemp.createTempSync('cover_test_');
    service = SongCoverService(
      api: api,
      webDavController: webDav,
      localMusicController: localMusic,
      httpClient: mockHttpClient,
    )..debugCacheDir = tempDir;
    await service.init();
  });

  group('SongCoverService 歌曲封面解析与缓存测试', () {
    test('1. 本地歌曲有内嵌封面时，优先使用内嵌封面且不发起联网搜索', () async {
      const song = Song(
        id: '/path/to/song1.mp3',
        title: '童话镇',
        artist: '陈一发儿',
        hash: 'hash_local_1',
        source: SongSource.local,
      );

      localMusic.mockEmbeddedCover = '/data/cache/covers/song1.jpg';

      final cover = await service.resolveCover(song);
      expect(cover, '/data/cache/covers/song1.jpg');
      expect(localMusic.lastUpdatedCoverUrl, '/data/cache/covers/song1.jpg');
      expect(api.lastSearchKeyword, isNull, reason: '有内嵌封面时不应联网搜索');
    });

    test('2. 本地歌曲无内嵌封面时，自动联网检索匹配高清封面并持久化', () async {
      const song = Song(
        id: '/path/to/song2.mp3',
        title: '晴天',
        artist: '周杰伦',
        hash: 'hash_local_2',
        source: SongSource.local,
      );

      localMusic.mockEmbeddedCover = null;
      api.searchResult = [
        const Song(
          id: 'kugou_1',
          title: '晴天',
          artist: '周杰伦',
          hash: 'matched_kugou_1',
          coverUrl: 'http://imge.kugou.com/qingtian.jpg',
        ),
      ];

      final cover = await service.resolveCover(song);
      expect(cover, 'http://imge.kugou.com/qingtian.jpg');
      expect(api.lastSearchKeyword, '晴天 周杰伦');
      expect(localMusic.lastUpdatedCoverUrl, 'http://imge.kugou.com/qingtian.jpg');

      // 再次查询已持久化缓存
      final cached = service.getCachedCover(song);
      expect(cached, 'http://imge.kugou.com/qingtian.jpg');
    });

    test('3. WebDAV 远程歌曲无内嵌封面时，自动联网搜索匹配并通知 WebDavController', () async {
      const song = Song(
        id: '/Music/华语/童话镇.mp3',
        title: '童话镇',
        artist: '陈一发儿',
        hash: 'webdav_hash_tonghuazhen',
        source: SongSource.webdav,
      );

      api.searchResult = [
        const Song(
          id: 'kugou_2',
          title: '童话镇',
          artist: '陈一发儿',
          hash: 'matched_kugou_2',
          coverUrl: 'http://imge.kugou.com/tonghuazhen.jpg',
        ),
      ];

      final cover = await service.resolveCover(song);
      expect(cover, 'http://imge.kugou.com/tonghuazhen.jpg');
      expect(webDav.lastUpdatedHash, 'webdav_hash_tonghuazhen');
      expect(webDav.lastUpdatedCoverUrl, 'http://imge.kugou.com/tonghuazhen.jpg');
    });

    test('4. 已有有效 coverUrl 的歌曲直接返回，不触发多余请求', () async {
      const song = Song(
        id: '/Music/华语/已解析.mp3',
        title: '已解析歌曲',
        artist: '测试歌手',
        hash: 'webdav_hash_resolved',
        coverUrl: 'https://imge.kugou.com/valid.jpg',
        source: SongSource.webdav,
      );

      final cover = await service.resolveCover(song);
      expect(cover, 'https://imge.kugou.com/valid.jpg');
      expect(api.lastSearchKeyword, isNull);
    });

    test('5. WebDAV 音频包含内嵌封面时，通过 Range 提取成功并落盘缓存，不触发联网搜索', () async {
      const song = Song(
        id: '/Music/has_embedded.mp3',
        title: '内嵌歌曲',
        artist: '内嵌歌手',
        hash: 'webdav_has_embedded_hash',
        source: SongSource.webdav,
      );

      final cover = await service.resolveCover(song);
      expect(cover, isNotNull);
      expect(cover!.endsWith('.jpg'), isTrue);
      expect(api.lastSearchKeyword, isNull, reason: '通过 Range 成功解析到内嵌封面时不应联网搜索');
      expect(webDav.lastUpdatedCoverUrl, cover);
    });

    test('6. WebDavController 封面更新与读取验证', () {
      final controller = WebDavController();
      controller.updateSongCover('test_hash', 'https://example.com/cover.jpg');
      expect(controller.getResolvedCover('test_hash'), 'https://example.com/cover.jpg');
    });
  });
}
