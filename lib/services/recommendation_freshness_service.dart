import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';
import 'cache_service.dart';

/// 推荐新鲜度与去腻服务：
/// - 推荐歌曲：过滤已收藏（可开关）、降权近期刚听过的歌、不足时自动用探索源补位；
/// - 首页探索歌单：与每日推荐零重叠，避免首页多处展示同一批歌；
/// - 推荐歌单：按日期 + 手动刷新轮次动态换页，排除已收藏歌单并记录近期曝光，
///   让每天和每次刷新都能看到不同的歌单。
class RecommendationFreshnessService {
  RecommendationFreshnessService({DateTime Function()? nowProvider})
      : _nowProvider = nowProvider ?? DateTime.now;

  static const _seenPlaylistsKey = 'cache_rec_seen_playlists_v1';
  static const _seenRetentionDays = 7;
  static const _maxSeenEntries = 150;

  final DateTime Function() _nowProvider;

  /// 当天日期键（本地日期，格式 `YYYY-MM-DD`）。
  String todayKey() {
    final now = _nowProvider();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  /// 按日期种子与手动刷新轮次计算推荐歌单页码（1..[maxPage]）。
  int computePlaylistPage({int refreshRound = 0, int maxPage = 5}) {
    if (maxPage <= 1) return 1;
    final now = _nowProvider();
    final daySeed = now.year * 372 + now.month * 31 + now.day;
    final offset = (daySeed + refreshRound) % maxPage;
    return offset + 1;
  }

  /// 对每日推荐曲目做去腻重排，并在过滤后不足 [minTargetCount] 时调用
  /// [fetchSupplement] 补充新歌。
  Future<List<Song>> curateDailySongs({
    required List<Song> rawSongs,
    required Set<String> likedHashes,
    required List<String> recentHashes,
    bool filterLiked = true,
    int minTargetCount = 25,
    Future<List<Song>> Function()? fetchSupplement,
  }) async {
    final normalizedLiked = _normalizeSet(likedHashes);
    final recentOrder = _buildRecentRank(recentHashes);

    final seen = <String>{};
    final curated = <Song>[];

    void addFiltered(Iterable<Song> source) {
      for (final song in source) {
        final key = song.hash.trim().toLowerCase();
        if (key.isEmpty || !seen.add(key)) continue;
        if (filterLiked && normalizedLiked.contains(key)) continue;
        curated.add(song);
      }
    }

    addFiltered(rawSongs);

    if (curated.length < minTargetCount && fetchSupplement != null) {
      try {
        final extra = await fetchSupplement();
        addFiltered(extra);
      } catch (_) {
        // 补充源失败时静默降级，不阻断主列表展示。
      }
    }

    // 极端兜底：若过滤后彻底为空（如所有推荐和补充恰好都在红心内），
    // 回退到去重后的原始列表，避免界面空白。
    if (curated.isEmpty && rawSongs.isNotEmpty) {
      final fallbackSeen = <String>{};
      for (final song in rawSongs) {
        final key = song.hash.trim().toLowerCase();
        if (key.isNotEmpty && fallbackSeen.add(key)) {
          curated.add(song);
        }
      }
    }

    return _demoteRecentSongs(curated, recentOrder);
  }

  /// 生成首页独立的「探索新歌」列表：与每日推荐零重叠，并按规则过滤已收藏与降权近期听过。
  List<Song> curateDiscoverySongs({
    required List<Song> candidates,
    required Set<String> excludeHashes,
    required Set<String> likedHashes,
    required List<String> recentHashes,
    bool filterLiked = true,
    int limit = 24,
  }) {
    final normalizedExclude = _normalizeSet(excludeHashes);
    final normalizedLiked = _normalizeSet(likedHashes);
    final recentOrder = _buildRecentRank(recentHashes);

    final seen = <String>{};
    final filtered = <Song>[];
    for (final song in candidates) {
      final key = song.hash.trim().toLowerCase();
      if (key.isEmpty || !seen.add(key)) continue;
      if (normalizedExclude.contains(key)) continue;
      if (filterLiked && normalizedLiked.contains(key)) continue;
      filtered.add(song);
    }

    final ranked = _demoteRecentSongs(filtered, recentOrder);
    if (ranked.length <= limit) return ranked;
    return ranked.sublist(0, limit);
  }

  /// 推荐歌单去重与新鲜度重排：
  /// 1. 排除用户已收藏/已创建的歌单；
  /// 2. 近 7 天未曝光的新歌单排最前；
  /// 3. 往日曝光过的按时间由旧到新排中间；
  /// 4. 当天已曝光的排到末尾。
  List<PlaylistSummary> curateRecommendedPlaylists({
    required List<PlaylistSummary> candidates,
    required Set<String> collectedPlaylistIds,
    required Map<String, String> seenPlaylists,
    String? today,
  }) {
    final currentDay = today ?? todayKey();
    final collected = _normalizeSet(collectedPlaylistIds);
    final deduped = <PlaylistSummary>[];
    final seenIds = <String>{};

    for (final playlist in candidates) {
      final id = playlist.id.trim();
      if (id.isEmpty) continue;
      final lowerId = id.toLowerCase();
      if (!seenIds.add(lowerId)) continue;
      if (collected.contains(lowerId)) continue;
      final sourceGid = playlist.sourceGlobalId?.trim().toLowerCase();
      if (sourceGid != null &&
          sourceGid.isNotEmpty &&
          collected.contains(sourceGid)) {
        continue;
      }
      deduped.add(playlist);
    }

    // 分桶保序：同一新鲜度等级内保持上游质量排序。
    final unseen = <PlaylistSummary>[];
    final seenEarlier = <MapEntry<String, PlaylistSummary>>[];
    final seenToday = <PlaylistSummary>[];

    for (final playlist in deduped) {
      final lastDay = seenPlaylists[playlist.id];
      if (lastDay == null || lastDay.isEmpty) {
        unseen.add(playlist);
      } else if (lastDay == currentDay) {
        seenToday.add(playlist);
      } else {
        seenEarlier.add(MapEntry(lastDay, playlist));
      }
    }

    seenEarlier.sort((a, b) => a.key.compareTo(b.key));
    return [
      ...unseen,
      ...seenEarlier.map((e) => e.value),
      ...seenToday,
    ];
  }

  /// 读取近 [_seenRetentionDays] 天内的推荐歌单曝光记录。
  /// 优先经 [cache] 读取（与统一缓存体系/清理机制对齐），未传时回落 SharedPreferences。
  Future<Map<String, String>> loadSeenPlaylists({CacheService? cache}) async {
    try {
      Map<dynamic, dynamic>? rawMap;
      if (cache != null) {
        final cached = await cache.read<Map<String, dynamic>>(
          _seenPlaylistsKey,
          decode: (json) => json,
          ttl: const Duration(days: _seenRetentionDays),
        );
        rawMap = cached?.data;
      } else {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_seenPlaylistsKey);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) rawMap = decoded;
        }
      }
      if (rawMap == null) return const {};
      final cutoff = _cutoffDayKey();
      final result = <String, String>{};
      for (final entry in rawMap.entries) {
        final key = entry.key?.toString() ?? '';
        final value = entry.value?.toString() ?? '';
        if (key.isNotEmpty &&
            value.isNotEmpty &&
            value.compareTo(cutoff) >= 0) {
          result[key] = value;
        }
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  /// 将本次展示在头部的 [topCount] 个歌单记入曝光记录，供次日与下次刷新轮换。
  Future<void> markPlaylistsShown(
    List<PlaylistSummary> playlists, {
    int topCount = 12,
    CacheService? cache,
  }) async {
    if (playlists.isEmpty) return;
    try {
      final current = Map<String, String>.of(
        await loadSeenPlaylists(cache: cache),
      );
      final today = todayKey();
      for (final playlist in playlists.take(topCount)) {
        if (playlist.id.isNotEmpty) {
          current[playlist.id] = today;
        }
      }
      if (current.length > _maxSeenEntries) {
        final entries = current.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        current
          ..clear()
          ..addEntries(entries.take(_maxSeenEntries));
      }
      if (cache != null) {
        await cache.write(_seenPlaylistsKey, Map<String, dynamic>.of(current));
      } else {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_seenPlaylistsKey, jsonEncode(current));
      }
    } catch (_) {
      // 曝光记录写入失败不影响主流程。
    }
  }

  /// 从近期播放历史与每日推荐中挑选 AI 相似扩散的种子 `album_audio_id`。
  ///
  /// 优先选**已收藏（红心）歌曲**作种子：AI 沿收藏风格扩散，推荐结果的
  /// 类型/风格与收藏库保持一致；结果在 curate 阶段仍会过滤已收藏曲目，
  /// 不会把收藏歌重复推回来。不足时再补近期常听与每日推荐的其他歌曲。
  List<String> pickSeedAudioIds({
    required List<Song> recentHistory,
    required List<Song> dailySongs,
    required Set<String> likedHashes,
    int maxSeeds = 5,
  }) {
    final normalizedLiked = _normalizeSet(likedHashes);
    final seeds = <String>[];
    final seen = <String>{};

    bool isLiked(Song song) {
      final key = song.hash.trim().toLowerCase();
      return key.isNotEmpty && normalizedLiked.contains(key);
    }

    void collectFrom(Iterable<Song> list) {
      for (final song in list) {
        if (seeds.length >= maxSeeds) return;
        final id = (song.albumAudioId ?? song.id).trim();
        if (id.isEmpty || int.tryParse(id) == null) continue;
        if (seen.add(id)) {
          seeds.add(id);
        }
      }
    }

    // 风格锚点优先级：近期常听中的收藏歌 → 每日推荐中的收藏歌
    // → 近期其他常听 → 每日推荐其他歌。
    collectFrom(recentHistory.where(isLiked));
    collectFrom(dailySongs.where(isLiked));
    collectFrom(recentHistory.where((s) => !isLiked(s)));
    collectFrom(dailySongs.where((s) => !isLiked(s)));
    return seeds;
  }

  String _cutoffDayKey() {
    final cutoff = _nowProvider().subtract(
      const Duration(days: _seenRetentionDays),
    );
    final m = cutoff.month.toString().padLeft(2, '0');
    final d = cutoff.day.toString().padLeft(2, '0');
    return '${cutoff.year}-$m-$d';
  }

  Set<String> _normalizeSet(Iterable<String> raw) {
    return {
      for (final item in raw)
        if (item.trim().isNotEmpty) item.trim().toLowerCase(),
    };
  }

  /// 构造 `hash -> recencyRank`（0 表示刚刚听过，数值越大表示越久之前听过）。
  Map<String, int> _buildRecentRank(List<String> recentHashes) {
    final map = <String, int>{};
    for (var i = 0; i < recentHashes.length; i++) {
      final key = recentHashes[i].trim().toLowerCase();
      if (key.isNotEmpty) {
        map.putIfAbsent(key, () => i);
      }
    }
    return map;
  }

  /// 未听过的新歌排前（保序），近期听过的排后（听得越久越靠前）。
  List<Song> _demoteRecentSongs(List<Song> songs, Map<String, int> recentRank) {
    if (songs.length <= 1 || recentRank.isEmpty) return songs;
    final fresh = <Song>[];
    final recent = <MapEntry<int, Song>>[];
    for (final song in songs) {
      final key = song.hash.trim().toLowerCase();
      final rank = recentRank[key];
      if (rank == null) {
        fresh.add(song);
      } else {
        recent.add(MapEntry(rank, song));
      }
    }
    // rank 越大说明越久以前听过，排在刚刚听过的前面。
    recent.sort((a, b) => b.key.compareTo(a.key));
    return [...fresh, ...recent.map((e) => e.value)];
  }
}
