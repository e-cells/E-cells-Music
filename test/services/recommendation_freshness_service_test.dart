import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/recommendation_freshness_service.dart';

Song _song(String hash, {String? albumAudioId}) {
  return Song(
    id: albumAudioId ?? hash,
    title: 'Song $hash',
    artist: 'Artist',
    hash: hash,
    albumAudioId: albumAudioId,
  );
}

PlaylistSummary _playlist(String id, {String? sourceGlobalId}) {
  return PlaylistSummary(
    id: id,
    title: 'Playlist $id',
    sourceGlobalId: sourceGlobalId ?? id,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('RecommendationFreshnessService.curateDailySongs', () {
    test('filters liked songs, demotes recent songs, and supplements new ones',
        () async {
      final service = RecommendationFreshnessService();
      final raw = [
        _song('liked_1'),
        _song('recent_newest'),
        _song('fresh_1'),
        _song('recent_older'),
        _song('liked_2'),
      ];

      final result = await service.curateDailySongs(
        rawSongs: raw,
        likedHashes: {'LIKED_1', 'liked_2'},
        recentHashes: ['recent_newest', 'recent_older'],
        filterLiked: true,
        minTargetCount: 5,
        fetchSupplement: () async => [
          _song('liked_1'), // 补充源里的已收藏也应被过滤
          _song('fresh_1'), // 重复项去重
          _song('extra_1'),
          _song('extra_2'),
        ],
      );

      // 未听过的新歌在前，近期听过的在后（越久之前听过越靠前）
      expect(
        result.map((s) => s.hash).toList(),
        ['fresh_1', 'extra_1', 'extra_2', 'recent_older', 'recent_newest'],
      );
    });

    test('keeps liked songs when filterLiked is false', () async {
      final service = RecommendationFreshnessService();
      final raw = [_song('liked_1'), _song('fresh_1')];

      final result = await service.curateDailySongs(
        rawSongs: raw,
        likedHashes: {'liked_1'},
        recentHashes: const [],
        filterLiked: false,
        minTargetCount: 2,
      );

      expect(result.map((s) => s.hash).toList(), ['liked_1', 'fresh_1']);
    });

    test('falls back to raw songs when filtering empties everything', () async {
      final service = RecommendationFreshnessService();
      final raw = [_song('liked_1'), _song('liked_2')];

      final result = await service.curateDailySongs(
        rawSongs: raw,
        likedHashes: {'liked_1', 'liked_2'},
        recentHashes: const [],
        filterLiked: true,
        fetchSupplement: () async => const [],
      );

      expect(result.map((s) => s.hash).toList(), ['liked_1', 'liked_2']);
    });
  });

  group('RecommendationFreshnessService.curateDiscoverySongs', () {
    test('excludes daily recommend songs and liked songs', () {
      final service = RecommendationFreshnessService();
      final candidates = [
        _song('daily_1'),
        _song('liked_1'),
        _song('recent_1'),
        _song('new_1'),
        _song('new_2'),
      ];

      final result = service.curateDiscoverySongs(
        candidates: candidates,
        excludeHashes: {'daily_1'},
        likedHashes: {'liked_1'},
        recentHashes: ['recent_1'],
        filterLiked: true,
        limit: 10,
      );

      expect(
        result.map((s) => s.hash).toList(),
        ['new_1', 'new_2', 'recent_1'],
      );
    });
  });

  group('RecommendationFreshnessService playlists rotation & seen tracking', () {
    test('computes rotating page across days and manual refresh rounds', () {
      final day1 = RecommendationFreshnessService(
        nowProvider: () => DateTime(2026, 12, 30),
      );
      final day2 = RecommendationFreshnessService(
        nowProvider: () => DateTime(2026, 12, 31),
      );

      final p1 = day1.computePlaylistPage(refreshRound: 0, maxPage: 5);
      final p1Next = day1.computePlaylistPage(refreshRound: 1, maxPage: 5);
      final p2 = day2.computePlaylistPage(refreshRound: 0, maxPage: 5);

      expect(p1, inInclusiveRange(1, 5));
      expect(p1Next, isNot(equals(p1)));
      expect(p2, isNot(equals(p1)));
    });

    test('excludes collected playlists and ranks unseen before earlier before today',
        () {
      final service = RecommendationFreshnessService(
        nowProvider: () => DateTime(2026, 12, 30),
      );

      final candidates = [
        _playlist('collected_1'),
        _playlist('seen_today'),
        _playlist('seen_2_days_ago'),
        _playlist('unseen_1'),
        _playlist('seen_5_days_ago'),
        _playlist('unseen_2'),
      ];

      final result = service.curateRecommendedPlaylists(
        candidates: candidates,
        collectedPlaylistIds: {'collected_1'},
        seenPlaylists: {
          'seen_today': '2026-12-30',
          'seen_2_days_ago': '2026-12-28',
          'seen_5_days_ago': '2026-12-25',
        },
        today: '2026-12-30',
      );

      expect(
        result.map((p) => p.id).toList(),
        [
          'unseen_1',
          'unseen_2',
          'seen_5_days_ago',
          'seen_2_days_ago',
          'seen_today',
        ],
      );
    });

    test('persists shown playlists and prunes expired entries', () async {
      final day1 = RecommendationFreshnessService(
        nowProvider: () => DateTime(2026, 12, 1),
      );
      await day1.markPlaylistsShown([_playlist('old_p')], topCount: 5);

      final day10 = RecommendationFreshnessService(
        nowProvider: () => DateTime(2026, 12, 15),
      );
      // 超过 7 天应被自动过滤
      expect(await day10.loadSeenPlaylists(), isEmpty);

      await day10.markPlaylistsShown([_playlist('fresh_p')], topCount: 5);
      final loaded = await day10.loadSeenPlaylists();
      expect(loaded['fresh_p'], '2026-12-15');
    });
  });

  group('RecommendationFreshnessService.pickSeedAudioIds', () {
    test('prefers liked songs as style-anchor seeds, then recent and daily', () {
      final service = RecommendationFreshnessService();
      final seeds = service.pickSeedAudioIds(
        recentHistory: [
          _song('h1', albumAudioId: '1001'), // liked
          _song('h2', albumAudioId: '1002'), // non-liked
          _song('h3', albumAudioId: 'not_numeric'), // 无效 id
        ],
        dailySongs: [
          _song('h4', albumAudioId: '1003'), // non-liked
          _song('h5', albumAudioId: '1004'), // liked
        ],
        likedHashes: {'h1', 'h5'},
        maxSeeds: 3,
      );

      // 收藏锚点优先（近期收藏 → 推荐收藏），再补近期常听。
      expect(seeds, ['1001', '1004', '1002']);
    });
  });
}
