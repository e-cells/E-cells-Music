import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 锁屏歌词界面样式。
class LockScreenLyricStyle {
  const LockScreenLyricStyle._();

  /// 经典滚动（参考酷狗/网易云）：封面高斯模糊背景 + 居中大时钟 + 多行平滑滚动歌词。
  static const String classic = 'classic';

  /// 唱片封面：封面模糊背景 + 居中旋转圆形封面 + 紧凑多行滚动歌词。
  static const String vinyl = 'vinyl';

  /// 极简纯黑（OLED 省电）：纯黑背景 + 靠左时钟与曲目 + 宽敞多行滚动歌词。
  static const String minimal = 'minimal';

  static const List<String> values = [classic, vinyl, minimal];

  static String labelOf(String style) {
    switch (style) {
      case vinyl:
        return '唱片封面';
      case minimal:
        return '极简纯黑';
      case classic:
      default:
        return '经典滚动';
    }
  }
}

/// Android 锁屏歌词对齐方式。
class LockScreenLyricAlignment {
  const LockScreenLyricAlignment._();

  static const String center = 'center';
  static const String left = 'left';

  static const List<String> values = [center, left];
}

/// Android 锁屏歌词外观配置。
///
/// 持久化于 `settings.lock_screen_lyric_settings`（JSON + 版本号），
/// 与桌面歌词的 [AndroidLyricSettings] 完全独立。
class LockScreenLyricSettings {
  static const double fontSizeMin = 16.0;
  static const double fontSizeMax = 32.0;

  static const String defaultStyle = LockScreenLyricStyle.classic;
  static const double defaultFontSize = 22.0;
  static const int defaultHighlightColorIndex = 0;
  static const String defaultAlignment = LockScreenLyricAlignment.center;
  static const bool defaultShowTranslation = true;

  /// 深色锁屏下的高对比度高亮色板。
  static const List<int> highlightPalette = [
    0xFFFFFFFF, // 纯白
    0xFFFFCA28, // 琥珀金
    0xFF00E5FF, // 冰川青
    0xFF69F0AE, // 薄荷绿
    0xFFFF80AB, // 樱花粉
    0xFFB388FF, // 淡紫
  ];

  const LockScreenLyricSettings({
    this.style = defaultStyle,
    this.fontSize = defaultFontSize,
    this.highlightColorIndex = defaultHighlightColorIndex,
    this.alignment = defaultAlignment,
    this.showTranslation = defaultShowTranslation,
  });

  final String style;
  final double fontSize;
  final int highlightColorIndex;
  final String alignment;
  final bool showTranslation;

  int get highlightColorValue =>
      highlightPalette[highlightColorIndex.clamp(0, highlightPalette.length - 1)];

  LockScreenLyricSettings withDefaults() => const LockScreenLyricSettings();

  LockScreenLyricSettings copyWith({
    String? style,
    double? fontSize,
    int? highlightColorIndex,
    String? alignment,
    bool? showTranslation,
  }) {
    return LockScreenLyricSettings(
      style: style ?? this.style,
      fontSize: fontSize ?? this.fontSize,
      highlightColorIndex: highlightColorIndex ?? this.highlightColorIndex,
      alignment: alignment ?? this.alignment,
      showTranslation: showTranslation ?? this.showTranslation,
    );
  }

  /// 持久化序列化（保存色板索引）。
  Map<String, dynamic> toMap() => {
        'style': style,
        'fontSize': fontSize,
        'highlightColorIndex': highlightColorIndex,
        'alignment': alignment,
        'showTranslation': showTranslation,
      };

  /// 下发 Android 原生通道的参数（附带实际 ARGB 颜色值）。
  Map<String, dynamic> toNativeMap() => {
        'style': style,
        'fontSize': fontSize,
        'highlightColor': highlightColorValue,
        'alignment': alignment,
        'showTranslation': showTranslation,
      };

  factory LockScreenLyricSettings.fromMap(Map<String, dynamic> map) {
    final colorIndex = ((map['highlightColorIndex'] as num?)?.toInt() ??
            defaultHighlightColorIndex)
        .clamp(0, highlightPalette.length - 1);
    return LockScreenLyricSettings(
      style: LockScreenLyricStyle.values.contains(map['style'])
          ? map['style'] as String
          : defaultStyle,
      fontSize: ((map['fontSize'] as num?)?.toDouble() ?? defaultFontSize)
          .clamp(fontSizeMin, fontSizeMax),
      highlightColorIndex: colorIndex,
      alignment: LockScreenLyricAlignment.values.contains(map['alignment'])
          ? map['alignment'] as String
          : defaultAlignment,
      showTranslation:
          map['showTranslation'] as bool? ?? defaultShowTranslation,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LockScreenLyricSettings &&
      other.style == style &&
      other.fontSize == fontSize &&
      other.highlightColorIndex == highlightColorIndex &&
      other.alignment == alignment &&
      other.showTranslation == showTranslation;

  @override
  int get hashCode => Object.hash(
        style,
        fontSize,
        highlightColorIndex,
        alignment,
        showTranslation,
      );
}

/// Android 锁屏歌词通道客户端（通道 `shiyin_music/lock_screen_lyrics`）。
class LockScreenLyricService {
  static const MethodChannel _channel =
      MethodChannel('shiyin_music/lock_screen_lyrics');

  static bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<bool> checkPermission() async {
    if (!isSupportedPlatform) return false;
    try {
      final result = await _channel.invokeMethod<bool>('checkPermission');
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> requestPermission() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('requestPermission');
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': enabled});
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> updateTrack({
    required String title,
    required String artist,
    String? coverUrl,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('updateTrack', {
        'title': title,
        'artist': artist,
        'coverUrl': coverUrl,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> loadLyrics({
    required List<Map<String, Object>> lines,
    required int positionMs,
    required bool isPlaying,
    double playbackSpeed = 1.0,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('loadLyrics', {
        'lyrics': jsonEncode(lines),
        'currentTimeMs': positionMs,
        'isPlaying': isPlaying,
        'playbackSpeed': playbackSpeed,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> setPlaybackState({
    required bool isPlaying,
    required int positionMs,
    double playbackSpeed = 1.0,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('setPlaybackState', {
        'isPlaying': isPlaying,
        'currentTimeMs': positionMs,
        'playbackSpeed': playbackSpeed,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> setPlaybackSpeed(double speed) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('setPlaybackSpeed', {'speed': speed});
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> showPreview() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('showPreview');
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> seekTo({required int positionMs}) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('seekTo', {'currentTimeMs': positionMs});
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> calibratePosition({required int positionMs}) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('calibratePosition', {
        'currentTimeMs': positionMs,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> updateSettings(LockScreenLyricSettings settings) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>(
        'updateSettings',
        settings.toNativeMap(),
      );
    } on MissingPluginException {
      // ignore
    }
  }

  /// 注册原生侧播控按钮回调（previous / togglePlay / next）。
  void setPlaybackActionHandler(void Function(String action)? handler) {
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPlaybackAction') {
        final args = call.arguments;
        if (args is Map && args['action'] is String) {
          handler(args['action'] as String);
        }
      }
    });
  }
}
