import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/personal_fm_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/playback_history_service.dart';

Song _song(
  String id, {
  String title = 'Song',
  String artist = 'Artist',
  String? albumAudioId,
}) {
  return Song(
    id: id,
    title: '$title $id',
    artist: artist,
    hash: 'hash_$id',
    albumAudioId: albumAudioId ?? '10001',
    source: SongSource.kugou,
  );
}

class _FakeMusicApi implements MusicApi {
  final List<Map<String, String?>> calls = [];
  int _batchCounter = 0;
  bool emptyFamiliar = false;

  /// 额外指定哪些 mode 返回空（未登录/上游冷启动模拟）。
  Set<String> emptyModes = const {};
  List<Song> aiSongs = const [];

  @override
  Future<List<Song>> personalFm({
    String action = 'play',
    String mode = 'normal',
    String? hash,
    String? songId,
    int? playTime,
  }) async {
    calls.add({
      'action': action,
      'mode': mode,
      'hash': hash,
      'songId': songId,
    });
    if (action == 'garbage') return const [];
    if ((emptyFamiliar && mode == 'familiar') || emptyModes.contains(mode)) {
      return const [];
    }
    _batchCounter++;
    final base = _batchCounter * 10;
    return [
      _song('${mode}_${base + 1}'),
      _song('${mode}_${base + 2}'),
      _song('${mode}_${base + 3}'),
    ];
  }

  @override
  Future<List<Song>> aiRecommend(List<String> albumAudioIds) async {
    return aiSongs;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHistoryService extends PlaybackHistoryService {
  _FakeHistoryService(this.items);

  final List<Song> items;

  @override
  Future<List<Song>> getHistory({int limit = 100}) async {
    return items.take(limit).toList();
  }
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  List<Song> queue = const [];

  List<Song> lastQueue = const [];
  int playCallCount = 0;
  int toggleCallCount = 0;
  int replaceQueueCallCount = 0;

  @override
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
  }) async {
    playCallCount++;
    currentSong = song;
    this.queue = List<Song>.of(queue ?? [song]);
    lastQueue = this.queue;
    isPlaying = true;
    notifyListeners();
  }

  @override
  Future<void> replaceQueue(List<Song> songs) async {
    replaceQueueCallCount++;
    queue = List<Song>.of(songs);
    lastQueue = queue;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    toggleCallCount++;
    isPlaying = !isPlaying;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('PersonalFmController', () {
    test('ofPlayer binds controller to player and clears on dispose', () {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);

      expect(PersonalFmController.ofPlayer(player), same(fm));

      fm.dispose();
      expect(PersonalFmController.ofPlayer(player), isNull);
    });

    test('calcTrackFrequency stays within each mode frequency range', () {
      final song = _song('101');
      for (final mode in PersonalFmMode.values) {
        final freq = PersonalFmController.calcTrackFrequency(song, mode);
        expect(freq, greaterThanOrEqualTo(mode.minFreq));
        expect(freq, lessThanOrEqualTo(mode.maxFreq));
      }
      final f1 = PersonalFmController.calcTrackFrequency(
        song,
        PersonalFmMode.normal,
      );
      final f2 = PersonalFmController.calcTrackFrequency(
        song,
        PersonalFmMode.normal,
      );
      expect(f1, equals(f2));
    });

    test('ensureReady loads pool without auto-playing by default, and auto-plays when autoPlay is true', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.ensureReady();

      expect(fm.songs.length, greaterThanOrEqualTo(3));
      expect(fm.isFmActive, isFalse);
      expect(fm.isCurrentChannelLoaded, isFalse);
      expect(player.playCallCount, 0);
      expect(player.isPlaying, isFalse);

      await fm.ensureReady(autoPlay: true);
      expect(fm.isFmActive, isTrue);
      expect(fm.isCurrentChannelPlaying, isTrue);
      expect(player.playCallCount, 1);
    });

    test('startRoaming activates FM, injects queue into player, and records history', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(
        api: api,
        player: player,
        random: math.Random(42),
      );
      addTearDown(fm.dispose);

      await fm.ensureReady();
      final candidate = fm.displayTrack!;
      await fm.startRoaming();

      expect(fm.isFmActive, isTrue);
      expect(fm.isCurrentChannelLoaded, isTrue);
      expect(fm.isCurrentChannelPlaying, isTrue);
      expect(fm.displayTrack?.hash, candidate.hash);
      expect(player.queue.length, fm.songs.length);
      expect(fm.history.length, 1);
      expect(fm.history.first.hash, candidate.hash);
    });

    test(
      'switchMode while playing automatically switches playback to new channel',
      () async {
        final api = _FakeMusicApi();
        final player = _FakePlayer();
        final fm = PersonalFmController(api: api, player: player);
        addTearDown(fm.dispose);

        await fm.ensureReady(autoPlay: true);
        expect(fm.isFmActive, isTrue);
        expect(fm.playingMode, PersonalFmMode.normal);
        expect(player.currentSong?.hash, contains('normal_'));

        // 正在播放默认漫游时切换到熟悉旋律，自动加载并起播熟悉旋律
        await fm.switchMode(PersonalFmMode.familiar);

        expect(fm.mode, PersonalFmMode.familiar);
        expect(fm.playingMode, PersonalFmMode.familiar);
        expect(fm.isCurrentChannelPlaying, isTrue);
        expect(player.currentSong?.hash, contains('familiar_'));

        // 再次点击熟悉旋律频道自动切到下一首
        final firstFamiliarHash = player.currentSong!.hash;
        await fm.selectChannel(PersonalFmMode.familiar);
        expect(player.currentSong?.hash, isNot(equals(firstFamiliarHash)));
        expect(player.currentSong?.hash, contains('familiar_'));
      },
    );

    test(
      'selectChannel switches and plays familiar channel when ordinary non-FM song was playing',
      () async {
        final api = _FakeMusicApi();
        final player = _FakePlayer();
        final fm = PersonalFmController(api: api, player: player);
        addTearDown(fm.dispose);

        // 用户正在播放一首普通歌单曲目
        await player.playSong(_song('ordinary_1'));
        expect(fm.isFmActive, isFalse);

        // 点击「熟悉旋律」立即切歌并进入熟悉旋律漫游
        await fm.selectChannel(PersonalFmMode.familiar);

        expect(fm.isFmActive, isTrue);
        expect(fm.playingMode, PersonalFmMode.familiar);
        expect(fm.isCurrentChannelPlaying, isTrue);
        expect(player.currentSong?.hash, contains('familiar_'));
      },
    );

    test(
      'familiar mode falls back to local history and AI recommendations when upstream returns empty',
      () async {
        final api = _FakeMusicApi()
          ..emptyFamiliar = true
          ..aiSongs = [
            _song('ai_rec_1', albumAudioId: '20001'),
            _song('ai_rec_2', albumAudioId: '20002'),
          ];
        final history = _FakeHistoryService([
          _song('hist_1', albumAudioId: '30001'),
          _song('hist_2', albumAudioId: '30002'),
        ]);
        final player = _FakePlayer();
        final fm = PersonalFmController(
          api: api,
          player: player,
          historyService: history,
          likedHashesProvider: () => {'hash_hist_2'},
          random: math.Random(7),
        );
        addTearDown(fm.dispose);

        await fm.ensureReady(autoPlay: true);
        expect(player.currentSong?.hash, contains('normal_'));

        // 上游 familiar 返回空，但通过本地常听 + AI 推荐成功兜底切歌，绝不残留 normal 曲目
        await fm.selectChannel(PersonalFmMode.familiar);

        expect(fm.mode, PersonalFmMode.familiar);
        expect(fm.playingMode, PersonalFmMode.familiar);
        expect(fm.songs, isNotEmpty);
        expect(
          fm.songs.every((s) => !s.hash.contains('normal_')),
          isTrue,
        );
        expect(player.currentSong?.hash, isNot(contains('normal_')));
      },
    );

    test(
      'switchMode with explicit autoPlay: false keeps global fmActive true while browsing new channel',
      () async {
        final api = _FakeMusicApi();
        final player = _FakePlayer();
        final fm = PersonalFmController(api: api, player: player);
        addTearDown(fm.dispose);

        await fm.ensureReady();
        await fm.startRoaming();
        final normalPlayingSong = player.currentSong!;

        await fm.switchMode(PersonalFmMode.small, autoPlay: false);

        expect(fm.mode, PersonalFmMode.small);
        expect(fm.isFmActive, isTrue);
        expect(fm.playingMode, PersonalFmMode.normal);
        expect(fm.playingModeLabel, '默认漫游');
        expect(fm.isCurrentChannelLoaded, isFalse);
        expect(fm.displayTrack?.hash, contains('small_'));
        expect(player.currentSong?.hash, normalPlayingSong.hash);

        await fm.switchMode(PersonalFmMode.normal, autoPlay: false);
        expect(fm.isCurrentChannelLoaded, isTrue);
        expect(fm.displayTrack?.hash, normalPlayingSong.hash);
      },
    );

    test('append pool while fmActive syncs expanded queue via replaceQueue', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.loadPool(autoPlay: false);
      await fm.startRoaming();
      final beforeLen = fm.songs.length;
      final beforeReplace = player.replaceQueueCallCount;

      await fm.loadPool(append: true);

      expect(fm.songs.length, greaterThan(beforeLen));
      expect(player.replaceQueueCallCount, greaterThan(beforeReplace));
      expect(player.queue.length, fm.songs.length);
    });

    test('dislikeSong on standby candidate swaps candidate without starting playback', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.loadPool(autoPlay: false);
      final firstCandidate = fm.displayTrack!;
      final secondCandidate = fm.songs[1];

      final removed = await fm.dislikeSong(firstCandidate);

      expect(removed?.hash, firstCandidate.hash);
      expect(player.playCallCount, 0);
      expect(fm.isFmActive, isFalse);
      expect(fm.displayTrack?.hash, secondCandidate.hash);
    });

    test('dislikeSong skips to next when removing currently playing song', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.loadPool(autoPlay: false);
      await fm.startRoaming();
      final first = fm.displayTrack!;
      final second = fm.songs[1];

      final removed = await fm.dislikeSong(first);

      expect(removed?.hash, first.hash);
      expect(fm.songs.any((s) => s.hash == first.hash), isFalse);
      expect(fm.displayTrack?.hash, second.hash);
      expect(
        api.calls.any(
          (c) => c['action'] == 'garbage' && c['hash'] == first.hash,
        ),
        isTrue,
      );
    });

    test('replayHistory replays a previous song', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.loadPool(autoPlay: false);
      await fm.startRoaming();
      final first = fm.displayTrack!;
      await fm.nextTrackAction();
      expect(fm.displayTrack?.hash, isNot(equals(first.hash)));

      await fm.replayHistory(first);
      expect(fm.displayTrack?.hash, first.hash);
    });

    test('togglePlay is a no-op while the loaded track is still preparing', () async {
      final api = _FakeMusicApi();
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.loadPool(autoPlay: false);
      await fm.startRoaming();
      expect(fm.isCurrentChannelLoaded, isTrue);

      // 模拟 PC 端 playSong 在途：currentSong 已设但引擎尚未出声。
      player
        ..isPlaying = false
        ..isPreparing = true
        ..notifyListeners();

      await fm.togglePlay();

      // 不得把在途起播当成「已暂停」去重复 toggle（否则刚出声就被打断）。
      expect(player.toggleCallCount, 0);
      expect(fm.isFmActive, isTrue);
    });

    test(
      'switchMode to a cached channel aligns playingMode before notifying listeners',
      () async {
        final api = _FakeMusicApi();
        final player = _FakePlayer();
        final fm = PersonalFmController(api: api, player: player);
        addTearDown(fm.dispose);

        // 预热两个频道的缓存池（不起播）。
        await fm.loadPool(mode: PersonalFmMode.normal, autoPlay: false);
        await fm.switchMode(PersonalFmMode.familiar, autoPlay: false);
        await fm.switchMode(PersonalFmMode.normal, autoPlay: false);
        expect(fm.songs, isNotEmpty);

        await fm.startRoaming();
        expect(fm.playingMode, PersonalFmMode.normal);

        // 记录切到已缓存频道过程中每次 notify 时的「漫游态已对齐到目标
        // 频道」判定：起播前的那次 notify 不得因 _playingMode 滞后而 false
        // （isCurrentChannelLoaded 还要求 currentSong 在新池中，那是
        // playAt 之后的语义，这里只验证对齐）。
        final alignedAtNotify = <bool>[];
        void listener() {
          if (fm.mode == PersonalFmMode.familiar) {
            alignedAtNotify.add(
              fm.isFmActive && fm.playingMode == PersonalFmMode.familiar,
            );
          }
        }

        fm.addListener(listener);
        await fm.switchMode(PersonalFmMode.familiar);
        fm.removeListener(listener);

        expect(fm.playingMode, PersonalFmMode.familiar);
        expect(alignedAtNotify, isNotEmpty);
        expect(
          alignedAtNotify,
          everyElement(isTrue),
          reason: '切到已缓存频道时，第一次 notify 前 _playingMode 就应对齐',
        );
      },
    );

    test('loadPool small mode falls back to normal stream when upstream is empty', () async {
      final api = _FakeMusicApi()..emptyModes = {'small'};
      final player = _FakePlayer();
      final fm = PersonalFmController(api: api, player: player);
      addTearDown(fm.dispose);

      await fm.switchMode(PersonalFmMode.small, autoPlay: false);

      expect(fm.lastError, isNull);
      expect(fm.songs, isNotEmpty);
      expect(
        api.calls.where((c) => c['mode'] == 'small').length,
        greaterThanOrEqualTo(1),
      );
      expect(
        api.calls.any((c) => c['mode'] == 'normal'),
        isTrue,
        reason: 'small 为空时应回退拉取 normal 流',
      );
    });
  });
}
