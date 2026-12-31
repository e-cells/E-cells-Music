import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/lock_screen_lyric_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LockScreenLyricSettings', () {
    test('toMap/fromMap 往返一致', () {
      const settings = LockScreenLyricSettings(
        style: LockScreenLyricStyle.vinyl,
        fontSize: 26.0,
        highlightColorIndex: 2,
        alignment: LockScreenLyricAlignment.left,
        showTranslation: false,
      );
      final restored = LockScreenLyricSettings.fromMap(settings.toMap());
      expect(restored, settings);
      expect(restored.style, LockScreenLyricStyle.vinyl);
      expect(restored.fontSize, 26.0);
      expect(restored.highlightColorIndex, 2);
      expect(restored.alignment, LockScreenLyricAlignment.left);
      expect(restored.showTranslation, isFalse);
    });

    test('越界字号、色板索引与非法枚举安全回退', () {
      final low = LockScreenLyricSettings.fromMap(const {
        'style': 'unknown_style',
        'fontSize': 8.0,
        'highlightColorIndex': -3,
        'alignment': 'right',
      });
      expect(low.style, LockScreenLyricSettings.defaultStyle);
      expect(low.fontSize, LockScreenLyricSettings.fontSizeMin);
      expect(low.highlightColorIndex, 0);
      expect(low.alignment, LockScreenLyricSettings.defaultAlignment);
      expect(low.showTranslation, isTrue);

      final high = LockScreenLyricSettings.fromMap(const {
        'style': LockScreenLyricStyle.minimal,
        'fontSize': 60.0,
        'highlightColorIndex': 99,
      });
      expect(high.style, LockScreenLyricStyle.minimal);
      expect(high.fontSize, LockScreenLyricSettings.fontSizeMax);
      expect(
        high.highlightColorIndex,
        LockScreenLyricSettings.highlightPalette.length - 1,
      );
    });

    test('toNativeMap 附带实际高亮 ARGB 颜色值', () {
      const settings = LockScreenLyricSettings(
        style: LockScreenLyricStyle.minimal,
        fontSize: 28.0,
        highlightColorIndex: 1,
        alignment: LockScreenLyricAlignment.left,
        showTranslation: false,
      );
      final nativeMap = settings.toNativeMap();
      expect(nativeMap['style'], LockScreenLyricStyle.minimal);
      expect(nativeMap['fontSize'], 28.0);
      expect(
        nativeMap['highlightColor'],
        LockScreenLyricSettings.highlightPalette[1],
      );
      expect(nativeMap['alignment'], LockScreenLyricAlignment.left);
      expect(nativeMap['showTranslation'], isFalse);
    });

    test('withDefaults 恢复出厂默认值', () {
      const custom = LockScreenLyricSettings(
        style: LockScreenLyricStyle.vinyl,
        fontSize: 30.0,
        highlightColorIndex: 4,
        alignment: LockScreenLyricAlignment.left,
        showTranslation: false,
      );
      expect(custom.withDefaults(), const LockScreenLyricSettings());
    });
  });

  group('LockScreenLyricService MethodChannel', () {
    const channel = MethodChannel('shiyin_music/lock_screen_lyrics');
    final recordedCalls = <MethodCall>[];

    setUp(() {
      recordedCalls.clear();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        recordedCalls.add(call);
        if (call.method == 'checkPermission') return true;
        return null;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('核心方法按预期参数下发到原生通道', () async {
      final service = LockScreenLyricService();
      expect(await service.checkPermission(), isTrue);
      await service.setEnabled(true);
      await service.updateTrack(
        title: '晴天',
        artist: '周杰伦',
        coverUrl: 'https://example.com/cover.jpg',
      );
      await service.updateSettings(
        const LockScreenLyricSettings(
          style: LockScreenLyricStyle.vinyl,
          fontSize: 24.0,
        ),
      );
      await service.loadLyrics(
        lines: const [
          {'timeMs': 1000, 'text': '故事的小黄花', 'translation': ''},
        ],
        positionMs: 1200,
        isPlaying: true,
        playbackSpeed: 1.5,
      );
      await service.setPlaybackState(
        isPlaying: true,
        positionMs: 2500,
        playbackSpeed: 1.5,
      );
      await service.setPlaybackSpeed(2.0);
      await service.showPreview();

      expect(
        recordedCalls.map((c) => c.method).toList(),
        [
          'checkPermission',
          'setEnabled',
          'updateTrack',
          'updateSettings',
          'loadLyrics',
          'setPlaybackState',
          'setPlaybackSpeed',
          'showPreview',
        ],
      );
      expect((recordedCalls[1].arguments as Map)['enabled'], isTrue);
      expect((recordedCalls[2].arguments as Map)['title'], '晴天');
      expect((recordedCalls[3].arguments as Map)['style'], 'vinyl');
      expect((recordedCalls[3].arguments as Map)['fontSize'], 24.0);
      expect((recordedCalls[4].arguments as Map)['playbackSpeed'], 1.5);
      expect((recordedCalls[5].arguments as Map)['playbackSpeed'], 1.5);
      expect((recordedCalls[6].arguments as Map)['speed'], 2.0);
    });

    test('原生 onPlaybackAction 反向回调触发 Dart 处理器', () async {
      final service = LockScreenLyricService();
      final actions = <String>[];
      service.setPlaybackActionHandler(actions.add);

      final codec = const StandardMethodCodec();
      final byteData = codec.encodeMethodCall(
        const MethodCall('onPlaybackAction', {'action': 'next'}),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        byteData,
        (_) {},
      );

      expect(actions, ['next']);
      service.setPlaybackActionHandler(null);
    });
  });
}
