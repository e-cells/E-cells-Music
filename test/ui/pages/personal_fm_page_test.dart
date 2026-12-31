import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/personal_fm_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/personal_fm_page.dart';
import 'package:shiyin_music/ui/player/netease_vinyl_disc.dart';
import 'package:shiyin_music/ui/widgets/app_song_row.dart';
import 'package:shiyin_music/ui/widgets/mini_player.dart';
import 'package:shiyin_music/ui/widgets/queue_sheet.dart';

class _FakeApi implements MusicApi {
  @override
  Future<List<Song>> personalFm({
    String action = 'play',
    String mode = 'normal',
    String? hash,
    String? songId,
    int? playTime,
  }) async {
    if (action == 'garbage') return const [];
    final label = switch (mode) {
      'familiar' => '熟悉曲目',
      'small' => '小众曲目',
      _ => '漫游曲目',
    };
    return [
      Song(
        id: '${mode}_1',
        title: '$label一',
        artist: '歌手甲',
        hash: 'hash_${mode}_1',
        albumName: '专辑A',
        source: SongSource.kugou,
      ),
      Song(
        id: '${mode}_2',
        title: '$label二',
        artist: '歌手乙',
        hash: 'hash_${mode}_2',
        albumName: '专辑B',
        source: SongSource.kugou,
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuth extends ChangeNotifier implements AuthController {
  final Set<String> _liked = {};

  @override
  Set<String> get likedHashes => Set<String>.unmodifiable(_liked);

  @override
  bool isLiked(Song song) => _liked.contains(song.hash);

  @override
  Future<void> toggleLike(Song song) async {
    if (!_liked.remove(song.hash)) {
      _liked.add(song.hash);
    }
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloads extends ChangeNotifier implements DownloadController {
  @override
  bool isDownloaded(Song song) => false;

  @override
  Future<void> download(Song song, AudioQuality quality) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  int toggleCallCount = 0;

  @override
  bool isWebDavFallback = false;

  @override
  String? errorMessage;

  @override
  AudioQuality audioQuality = AudioQuality.high;

  @override
  PlaybackMode playbackMode = PlaybackMode.playlistLoop;

  @override
  String get playbackModeLabel => '列表循环';

  @override
  Duration duration = const Duration(minutes: 3, seconds: 40);

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier<Duration>(
    const Duration(seconds: 20),
  );

  @override
  List<Song> queue = const [];

  int playCallCount = 0;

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
    isPlaying = true;
    notifyListeners();
  }

  @override
  Future<void> replaceQueue(List<Song> songs) async {
    queue = List<Song>.of(songs);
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
  testWidgets(
    'PersonalFmPage renders NetEase immersion FM player, auto-plays on channel switch, and protects blind-box queue',
    (tester) async {
      debugDesktopFormFactorOverride = false;
      addTearDown(() => debugDesktopFormFactorOverride = null);

      final api = _FakeApi();
      final auth = _FakeAuth();
      final player = _FakePlayer();
      final downloads = _FakeDownloads();
      final controller = PersonalFmController(api: api, player: player);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: PersonalFmPage(
            api: api,
            auth: auth,
            player: player,
            downloads: downloads,
            controller: controller,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      // 1. 网易云沉浸式全屏界面：进页自动起播默认漫游，不叠放冗余 MiniPlayer，不剧透第二首待播曲目
      expect(find.text('默认漫游'), findsOneWidget);
      expect(find.text('熟悉旋律'), findsOneWidget);
      expect(find.text('小众发现'), findsOneWidget);
      expect(find.byType(AppSongRow), findsNothing);
      expect(find.byType(MiniPlayer), findsNothing);
      expect(player.isPlaying, isTrue);
      expect(player.currentSong?.title, '漫游曲目一');
      expect(find.text('漫游曲目一'), findsOneWidget);
      expect(find.text('漫游曲目二'), findsNothing);

      // 2. 正在播放默认漫游时，点击「熟悉旋律」胶囊立即自动切换到熟悉旋律曲目一并播放
      await tester.tap(find.text('熟悉旋律'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(controller.mode, PersonalFmMode.familiar);
      expect(controller.playingMode, PersonalFmMode.familiar);
      expect(player.currentSong?.title, '熟悉曲目一');
      expect(find.text('熟悉曲目一'), findsOneWidget);
      expect(find.text('熟悉曲目二'), findsNothing);

      // 3. 再次点击「熟悉旋律」胶囊，立即自动切到下一首「熟悉曲目二」
      await tester.tap(find.text('熟悉旋律'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.currentSong?.title, '熟悉曲目二');
      expect(find.text('熟悉曲目二'), findsOneWidget);

      // 4. 切换到「小众发现」同样自动起播，点击底部「不感兴趣」心碎按钮自动切到下一首
      await tester.tap(find.text('小众发现'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(player.currentSong?.title, '小众曲目一');

      await tester.tap(find.byIcon(Icons.heart_broken_outlined));
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.currentSong?.title, '小众曲目二');

      // 5. 全局播放队列弹层依然处于盲盒保护态，绝不剧透待播列表
      final ctx = tester.element(find.byType(PersonalFmPage));
      showQueueSheet(ctx, player);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('盲盒电台不展示待播列表'), findsOneWidget);
      Navigator.of(tester.element(find.text('盲盒电台不展示待播列表'))).pop();
      await tester.pump(const Duration(milliseconds: 350));
    },
  );

  testWidgets(
    'PersonalFmPage portrait phone layout supports skip-next, vinyl-lyric flip, like, and history sheet',
    (tester) async {
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(() {
        debugDesktopFormFactorOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final api = _FakeApi();
      final auth = _FakeAuth();
      final player = _FakePlayer();
      final downloads = _FakeDownloads();
      final controller = PersonalFmController(api: api, player: player);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: PersonalFmPage(
            api: api,
            auth: auth,
            player: player,
            downloads: downloads,
            controller: controller,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(player.currentSong?.title, '漫游曲目一');

      // 点击底部「下一首」按钮直接切歌
      await tester.tap(find.byIcon(Icons.skip_next_rounded));
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.currentSong?.title, '漫游曲目二');

      // 点击红心收藏
      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pump();
      expect(auth.isLiked(player.currentSong!), isTrue);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

      // 点击「刚听过」打开历史抽屉，可看到刚才听过的两首歌并点击回放第一首
      await tester.tap(find.byIcon(Icons.history_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('刚听过的漫游曲目'), findsOneWidget);
      await tester.tap(find.text('漫游曲目一'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(player.currentSong?.title, '漫游曲目一');
    },
  );

  testWidgets(
    'PersonalFmPage desktop layout ignores play taps while preparing and switches channels instantly',
    (tester) async {
      debugDesktopFormFactorOverride = true;
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDesktopFormFactorOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final api = _FakeApi();
      final auth = _FakeAuth();
      final player = _FakePlayer();
      final downloads = _FakeDownloads();
      final controller = PersonalFmController(api: api, player: player);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: PersonalFmPage(
            api: api,
            auth: auth,
            player: player,
            downloads: downloads,
            controller: controller,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 桌面宽屏走分栏舞台，进页自动起播默认漫游。
      expect(find.byType(NeteaseVinylDisc), findsOneWidget);
      expect(player.currentSong?.title, '漫游曲目一');
      expect(player.isPlaying, isTrue);
      final playTooltip = find.byTooltip('暂停');
      expect(playTooltip, findsOneWidget);

      // 1. 加载中（isPreparing）点主播放钮必须被忽略，不得触发 toggle。
      player
        ..isPreparing = true
        ..notifyListeners();
      await tester.pump();
      expect(find.byTooltip('正在加载'), findsOneWidget);
      final togglesBefore = player.toggleCallCount;
      await tester.tap(find.byTooltip('正在加载'), warnIfMissed: false);
      await tester.pump();
      expect(player.toggleCallCount, togglesBefore);
      expect(player.isPlaying, isTrue, reason: '在途起播不得被打断');

      // 2. 加载完成后主播放钮恢复为暂停键，点按可暂停。
      player
        ..isPreparing = false
        ..notifyListeners();
      await tester.pump();
      await tester.tap(find.byTooltip('暂停'));
      await tester.pump();
      expect(player.isPlaying, isFalse);
      expect(find.byTooltip('开始漫游'), findsOneWidget);

      // 3. 分栏布局：暂停态点唱片等同播放。
      await tester.tap(find.byType(NeteaseVinylDisc));
      await tester.pump();
      expect(player.isPlaying, isTrue);

      // 4. 点「熟悉旋律」立即切歌并起播（不得停留在默认漫游曲目）。
      await tester.tap(find.text('熟悉旋律'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.mode, PersonalFmMode.familiar);
      expect(controller.playingMode, PersonalFmMode.familiar);
      expect(player.currentSong?.title, '熟悉曲目一');
      expect(player.isPlaying, isTrue);
      expect(find.byTooltip('暂停'), findsOneWidget);

      // 5. 点「小众发现」同样立即切歌。
      await tester.tap(find.text('小众发现'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.playingMode, PersonalFmMode.small);
      expect(player.currentSong?.title, '小众曲目一');
      expect(player.isPlaying, isTrue);
    },
  );
}
