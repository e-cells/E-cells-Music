import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/local_music_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/controllers/webdav_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cache_service.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/app_shell.dart';
import 'package:shiyin_music/ui/pages/library_page.dart';
import 'package:shiyin_music/ui/pages/player_page.dart';
import 'package:shiyin_music/ui/player/landscape_player.dart';
import 'package:shiyin_music/ui/widgets/car_left_player_panel.dart';
import 'package:shiyin_music/ui/widgets/touch_sidebar.dart';

class _FakeMusicApi implements MusicApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCache implements CacheService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  Song? currentSong = const Song(
    id: 'test_1',
    title: '海阔天空',
    artist: 'Beyond',
    hash: 'hash_beyond_1',
    duration: Duration(minutes: 5),
  );

  @override
  bool isPlaying = true;

  @override
  bool isPreparing = false;

  @override
  Duration position = const Duration(minutes: 1);

  @override
  Duration duration = const Duration(minutes: 5);

  @override
  Duration smoothPosition = const Duration(minutes: 1);

  @override
  final ValueNotifier<Duration> positionListenable =
      ValueNotifier(const Duration(minutes: 1));

  @override
  List<Song> queue = const [
    Song(
      id: 'test_1',
      title: '海阔天空',
      artist: 'Beyond',
      hash: 'hash_beyond_1',
      duration: Duration(minutes: 5),
    ),
  ];

  @override
  PlaybackMode playbackMode = PlaybackMode.playlistLoop;

  @override
  String get playbackModeLabel => '列表循环';

  @override
  AudioQuality audioQuality = AudioQuality.lossless;

  @override
  AudioQuality actualAudioQuality = AudioQuality.lossless;

  @override
  List<LyricLine> lyrics = const [
    LyricLine(time: Duration.zero, text: '今天我 寒夜里看雪飘过'),
    LyricLine(time: Duration(seconds: 10), text: '怀着冷却了的心窝漂远方'),
  ];

  @override
  bool keepScreenOnEnabled = false;

  @override
  bool isAudioEffectsSupported = false;

  @override
  bool isDesktopLyricsSupported = false;

  @override
  bool desktopLyricsEnabled = false;

  @override
  bool hasLyricOffset = false;

  @override
  Duration lyricOffset = Duration.zero;

  @override
  Duration lyricPosition = const Duration(minutes: 1);

  @override
  int activeLyricIndex = 0;

  @override
  bool isScrubbing = false;

  @override
  SongClimax? get climax => null;

  bool get hasActiveEffects => false;

  @override
  WebDavController? get webDavController => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLiked(Song song) => true;

  @override
  int get likedCount => 88;

  @override
  List<PlaylistSummary> get createdPlaylists => const [];

  @override
  List<PlaylistSummary> get collectedPlaylists => const [];

  @override
  List<PlaylistSummary> get collectedAlbums => const [];

  @override
  UserProfile? get profile => null;

  @override
  UserVipInfo? get vipInfo => null;

  @override
  bool get isLoggedIn => false;

  @override
  PlaylistSummary? get likedPlaylist => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadController extends ChangeNotifier implements DownloadController {
  @override
  List<Song> get downloadedSongs => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLocalMusicController extends ChangeNotifier implements LocalMusicController {
  @override
  List<Song> get songs => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDesktopFormFactorOverride = false;
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('手机横屏未开启车机模式时进入 PlayerPage：优雅进入双拼分栏且无像素溢出', (tester) async {
    // 模拟典型的 800x380 紧凑手机横屏
    tester.view.physicalSize = const Size(800, 380);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final theme = ThemeController();
    await theme.setCarModeEnabled(false);

    final player = _FakePlayerController();
    final auth = _FakeAuthController();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: PlayerPage(player: player, auth: auth),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 验证渲染了横屏双拼大屏组件 LandscapePlayerContent，而不是竖屏海报 PosterPlayerPage
    expect(find.byType(LandscapePlayerContent), findsOneWidget);
    // 验证右侧歌词面板正常渲染
    expect(find.byType(LandscapeRightPanel), findsOneWidget);
    // 验证黑胶唱片正常渲染
    expect(find.byType(LandscapeArtworkShowcase), findsOneWidget);
    // 验证测试过程没有任何异常抛出
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机横屏未开启车机模式时 AppShell：采用紧凑侧栏导航，底部不被悬浮底栏遮挡', (tester) async {
    tester.view.physicalSize = const Size(700, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final theme = ThemeController();
    await theme.setCarModeEnabled(false);

    await tester.pumpWidget(
      MaterialApp(
        home: AppShell(
          api: _FakeMusicApi(),
          auth: _FakeAuthController(),
          player: _FakePlayerController(),
          cache: _FakeCache(),
          theme: theme,
          downloads: _FakeDownloadController(),
          localMusic: _FakeLocalMusicController(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 验证左侧使用紧凑 TouchSidebar（compact = true）
    final sidebar = tester.widget<TouchSidebar>(find.byType(TouchSidebar));
    expect(sidebar.compact, isTrue);

    // 验证底部悬浮栏已被安全移除，不遮挡横屏内容
    expect(find.byKey(const Key('floating_bottom_bar')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('车机模式左侧播放面板包含音质徽标胶囊与加粗防颠簸进度条', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = _FakePlayerController();
    final auth = _FakeAuthController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CarLeftPlayerPanel(player: player, auth: auth),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 验证渲染了音质徽标胶囊（Hi-Res无损）
    expect(find.text('Hi-Res无损'), findsOneWidget);
    // 验证渲染了加粗的防颠簸滑动条
    final sliderTheme = tester.widget<SliderTheme>(find.byType(SliderTheme));
    expect(sliderTheme.data.trackHeight, 4.0);
    expect(
      (sliderTheme.data.thumbShape as RoundSliderThumbShape).enabledThumbRadius,
      7.0,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的页面快捷卡片正确显示收藏/本地/下载歌曲数量', (tester) async {
    final auth = _FakeAuthController();
    final local = _FakeLocalMusicController();
    final downloads = _FakeDownloadController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryPage(
            api: _FakeMusicApi(),
            auth: auth,
            player: _FakePlayerController(),
            downloads: downloads,
            theme: ThemeController(),
            localMusic: local,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 验证数字均能正常显示，不会出现只有单个“首”字缺少数字的 regression
    expect(find.text('88 首'), findsOneWidget);
    expect(find.text('0 首'), findsNWidgets(2)); // 本地与已下载均为 0 首
    expect(find.text('播放历史'), findsOneWidget);
    expect(find.text(' 首'), findsNothing);
  });
}
