import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/webdav_controller.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  group('下架歌曲解析与 WebDAV 关联测试', () {
    test('酷狗无 hash 下架歌曲保全解析不被丢弃，且生成唯一稳定的 unavail_ hash', () {
      final json = <String, dynamic>{
        'audio_name': '周杰伦 - 枫',
        'author_name': '周杰伦',
        'audio_id': '1234567',
        'hash': '', // 酷狗已下架无音频
      };

      final song = Song.fromPlaylist(json);
      expect(song.title, equals('枫'));
      expect(song.artist, equals('周杰伦'));
      expect(song.id, equals('1234567'));
      expect(song.hash, startsWith('unavail_1234567'));
      expect(song.isKugouUnavailable, isTrue);
    });

    test('正常歌曲保持原有 hash 与有效状态', () {
      final json = <String, dynamic>{
        'audio_name': '周杰伦 - 晴天',
        'author_name': '周杰伦',
        'audio_id': '88888',
        'hash': 'ABCDEF1234567890',
      };

      final song = Song.fromPlaylist(json);
      expect(song.hash, equals('ABCDEF1234567890'));
      expect(song.isKugouUnavailable, isFalse);
    });
  });

  group('WebDavController 搜索与匹配测试', () {
    test('searchSongs 支持按歌名、歌手与路径模糊搜索', () {
      final controller = WebDavController();
      final song1 = Song(
        id: '/music/周杰伦/枫.mp3',
        title: '枫',
        artist: '周杰伦',
        hash: 'webdav_feng',
        source: SongSource.webdav,
      );
      final song2 = Song(
        id: '/music/林俊杰/江南.flac',
        title: '江南',
        artist: '林俊杰',
        hash: 'webdav_jiangnan',
        source: SongSource.webdav,
      );

      // 直接填充 playlists 触发内部索引构建
      controller.setPlaylistsForTesting([
        WebDavFolderPlaylist(
          folderName: '周杰伦',
          folderPath: '/music/周杰伦',
          songs: [song1],
        ),
        WebDavFolderPlaylist(
          folderName: '林俊杰',
          folderPath: '/music/林俊杰',
          songs: [song2],
        ),
      ]);

      // 搜索歌名
      final results1 = controller.searchSongs('枫');
      expect(results1.length, equals(1));
      expect(results1.first.title, equals('枫'));

      // 搜索歌手
      final results2 = controller.searchSongs('林俊杰');
      expect(results2.length, equals(1));
      expect(results2.first.title, equals('江南'));

      // 空搜索
      expect(controller.searchSongs(''), isEmpty);
      expect(controller.searchSongs('未知不存在的歌名'), isEmpty);

      // 匹配替补检测
      final unavailableKugouSong = Song(
        id: '1234567',
        title: '枫',
        artist: '周杰伦',
        hash: 'unavail_1234567',
      );
      expect(controller.hasMatchingSong(unavailableKugouSong), isTrue);
      expect(controller.findMatchingSong(unavailableKugouSong)?.id, equals('/music/周杰伦/枫.mp3'));
    });
  });

  group('WebDavController 收藏管理与联动测试', () {
    test('addLikedSongs / removeLikedSongs / toggleLike 状态维护正确', () async {
      final controller = WebDavController();
      final song = Song(
        id: '/music/陈一发儿/童话镇.mp3',
        title: '童话镇',
        artist: '陈一发儿',
        hash: 'webdav_tonghuazhen',
        source: SongSource.webdav,
      );

      expect(controller.isLiked(song), isFalse);
      await controller.toggleLike(song);
      expect(controller.isLiked(song), isTrue);
      expect(controller.likedSongs.length, equals(1));
      expect(controller.likedSongs.first.title, equals('童话镇'));

      await controller.toggleLike(song);
      expect(controller.isLiked(song), isFalse);
      expect(controller.likedSongs, isEmpty);

      // 批量加入
      await controller.addLikedSongs([song]);
      expect(controller.isLiked(song), isTrue);

      // 批量移除
      await controller.removeLikedSongs([song]);
      expect(controller.isLiked(song), isFalse);
    });
  });
}
