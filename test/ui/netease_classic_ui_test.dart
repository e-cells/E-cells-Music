import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/netease_theme_extension.dart';
import 'package:shiyin_music/ui/player/netease_vinyl_disc.dart';
import 'package:shiyin_music/ui/widgets/netease_mini_player_bar.dart';

class _FakeAuth extends ChangeNotifier implements AuthController {
  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  Song? currentSong = const Song(
    id: 's1',
    title: '晴天',
    artist: '周杰伦',
    hash: 'h1',
    source: SongSource.kugou,
  );

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  bool isWebDavFallback = false;

  @override
  String? errorMessage;

  @override
  Duration duration = const Duration(minutes: 4, seconds: 29);

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier<Duration>(
    const Duration(seconds: 45),
  );

  int toggleCount = 0;

  @override
  Future<void> togglePlay() async {
    toggleCount++;
    isPlaying = !isPlaying;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('ThemeController NetEase classic defaults & migration', () {
    test('defaults to NetEase red #EC4141, system themeMode and vinyl cover', () async {
      SharedPreferences.setMockInitialValues({});
      final tc = ThemeController();
      await tc.load();

      expect(tc.seedColor, const Color(0xFFEC4141));
      expect(tc.themeMode, ThemeMode.system);
      expect(tc.vinylCoverMode, isTrue);
    });

    test('migrates legacy gold and classic blue defaults to NetEase red once', () async {
      for (final legacy in const [Color(0xFFF6A200), Color(0xFF1478FF)]) {
        SharedPreferences.setMockInitialValues({
          'theme.seed_color': legacy.toARGB32(),
        });
        final tc = ThemeController();
        await tc.load();
        expect(tc.seedColor, const Color(0xFFEC4141));
      }
    });

    test('preserves custom user seed color during migration', () async {
      const customBlue = Color(0xFF009AF3);
      SharedPreferences.setMockInitialValues({
        'theme.seed_color': customBlue.toARGB32(),
      });
      final tc = ThemeController();
      await tc.load();

      expect(tc.seedColor, customBlue);
    });

    test('persists themeMode and vinylCoverMode toggles', () async {
      SharedPreferences.setMockInitialValues({});
      final tc = ThemeController();
      await tc.load();

      await tc.setThemeMode(ThemeMode.dark);
      await tc.setVinylCoverMode(false);
      expect(tc.themeMode, ThemeMode.dark);
      expect(tc.vinylCoverMode, isFalse);

      final tc2 = ThemeController();
      await tc2.load();
      expect(tc2.themeMode, ThemeMode.dark);
      expect(tc2.vinylCoverMode, isFalse);
    });
  });

  group('NeteasePalette & AppTheme', () {
    test('injects PC-aligned light and dark NeteasePalette tokens', () {
      final light = AppTheme.light();
      final dark = AppTheme.dark();

      final lightPalette = light.extension<NeteasePalette>()!;
      final darkPalette = dark.extension<NeteasePalette>()!;

      expect(lightPalette.accent, const Color(0xFFEC4141));
      expect(lightPalette.bgApp, const Color(0xFFF5F5F7));
      expect(lightPalette.bgSurface, const Color(0xFFFFFFFF));
      expect(lightPalette.borderHairline, const Color(0xFFE5E5E7));

      expect(darkPalette.bgApp, const Color(0xFF161618));
      expect(darkPalette.bgSurface, const Color(0xFF202024));
      expect(darkPalette.borderHairline, const Color(0xFF2E2E34));
    });
  });

  group('NeteaseVinylDisc & NeteaseMiniPlayerBar widgets', () {
    testWidgets('NeteaseVinylDisc switches between vinyl and square modes', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Center(
              child: NeteaseVinylDisc(
                coverUrl: null,
                playing: false,
                size: 200,
                vinylMode: true,
                onTap: () => tapped = true,
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('vinyl-mode')), findsOneWidget);
      await tester.tap(find.byType(NeteaseVinylDisc));
      expect(tapped, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: Center(
              child: NeteaseVinylDisc(
                coverUrl: null,
                playing: false,
                size: 200,
                vinylMode: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('square-mode')), findsOneWidget);
    });

    testWidgets('NeteaseMiniPlayerBar displays track and toggles playback', (
      tester,
    ) async {
      final player = _FakePlayer();
      final auth = _FakeAuth();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            bottomNavigationBar: NeteaseMiniPlayerBar(
              player: player,
              auth: auth,
            ),
          ),
        ),
      );

      expect(find.textContaining('晴天'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      expect(player.toggleCount, 1);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    });
  });
}
