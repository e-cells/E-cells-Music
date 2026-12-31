import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/device_info_service.dart';
import '../ui/adaptive_layout.dart';
import '../ui/form_factor.dart';

/// 全局个性化设置控制器。
///
/// 管理：
/// - 全局种子色（影响配色方案）
/// - 自定义全局背景图（开关 + 图片路径 + 透明度）
///
/// 通过 SharedPreferences 持久化，通过 ChangeNotifier 驱动 UI 重建。
class ThemeController extends ChangeNotifier {
  ThemeController() {
    _instance = this;
  }

  static ThemeController? _instance;
  static ThemeController get instance => _instance ??= ThemeController();

  // ===== SharedPreferences keys =====
  static const _seedColorKey = 'theme.seed_color';
  static const _themeModeKey = 'theme.theme_mode';
  static const _vinylCoverModeKey = 'theme.vinyl_cover_mode';
  static const _neteaseSkinMigratedKey = 'theme.v3_netease_skin_migrated';
  static const _bgEnabledKey = 'theme.bg_enabled';
  static const _bgImagePathKey = 'theme.bg_image_path';
  static const _bgOpacityKey = 'theme.bg_opacity';
  static const _landscapeEnabledKey = 'theme.landscape_enabled';
  static const _carModeEnabledKey = 'theme.car_mode_enabled';
  static const _fontScaleKey = 'theme.font_scale';

  /// 旧版本默认种子色（拾音金 / 早期经典蓝），用于首次升级自动迁移至网易云经典红。
  static const _legacyDefaultSeedColors = <Color>[
    Color(0xFFF6A200),
    Color(0xFF1478FF),
  ];

  /// 全局字体大小档位（1.0 = 标准，1.1 = 大，1.2 = 特大）。
  static const fontScaleOptions = [1.0, 1.1, 1.2];

  /// 车机模式下文字放大倍数（远距离观看更清晰）。
  static const double carModeFontScaleFactor = 1.12;

  /// 预设皮肤/种子色列表（首位即默认配色，前三位与 PC 端官方皮肤完全对齐）。
  static const presetColors = <_PresetColor>[
    _PresetColor(name: '网易云红', color: Color(0xFFEC4141)),
    _PresetColor(name: '酷狗蓝', color: Color(0xFF009AF3)),
    _PresetColor(name: '易格橙', color: Color(0xFFFF6A00)),
    _PresetColor(name: '拾音金', color: Color(0xFFF6A200)),
    _PresetColor(name: '经典蓝', color: Color(0xFF1478FF)),
    _PresetColor(name: '清新绿', color: Color(0xFF24C768)),
    _PresetColor(name: '优雅紫', color: Color(0xFF8B5CF6)),
    _PresetColor(name: '樱花粉', color: Color(0xFFEC4899)),
    _PresetColor(name: '天际青', color: Color(0xFF06B6D4)),
    _PresetColor(name: '石墨灰', color: Color(0xFF64748B)),
  ];

  /// 项目默认种子色（网易云经典红，对齐 PC 端 app.css）。
  static const defaultSeedColor = Color(0xFFEC4141);

  Color _seedColor = defaultSeedColor;
  ThemeMode _themeMode = ThemeMode.system;
  bool _vinylCoverMode = true;
  bool _backgroundEnabled = false;
  String? _backgroundImagePath;
  double _backgroundOpacity = 0.15;
  bool _landscapeEnabled = false;
  bool _carModeEnabled = false;
  double _fontScale = 1.0;
  // 车机检测结果缓存（设备不变，启动时检测一次）。
  bool _isAutomotiveDevice = false;

  bool? _lastAppliedIsTablet;
  bool? _lastAppliedLandscapeEnabled;
  bool? _lastAppliedCarModeEnabled;

  Color get seedColor => _seedColor;
  ThemeMode get themeMode => _themeMode;
  bool get vinylCoverMode => _vinylCoverMode;
  bool get backgroundEnabled => _backgroundEnabled;
  String? get backgroundImagePath => _backgroundImagePath;
  double get backgroundOpacity => _backgroundOpacity;
  bool get landscapeEnabled => _landscapeEnabled;

  /// 车机模式开关（仅移动形态生效：桌面恒 false）。
  ///
  /// PC 窗口恒横屏，若把移动端残留的开关值当真，全项目约 18 处
  /// `横屏 && carModeEnabled` 的车机分支会把车机/移动布局整套套到桌面
  /// （AppShell 早已桌面先行返回，页面层缺同款护栏）；与该契约收敛到
  /// 本唯一判定入口。开关 UI 本就只在移动端展示，桌面读到的必为残留值。
  bool get carModeEnabled => _carModeEnabled && !isDesktopFormFactor;
  double get fontScale => _fontScale;
  bool get isAutomotiveDevice => _isAutomotiveDevice;

  /// 是否使用了非默认种子色。
  bool get hasCustomSeedColor => _seedColor != defaultSeedColor;

  /// 检测是否为 Android Automotive 车机并缓存结果。
  /// 设备类型不变，启动时调用一次即可。须在 [load] 之前调用，
  /// 以便首次安装时据检测结果决定车机模式默认值。
  Future<void> detectAutomotive(DeviceInfoService deviceInfo) async {
    _isAutomotiveDevice = await deviceInfo.isAutomotive();
  }

  /// 加载持久化设置。
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final colorValue = prefs.getInt(_seedColorKey);
    final migrated = prefs.getBool(_neteaseSkinMigratedKey) ?? false;
    if (colorValue != null) {
      final loaded = Color(colorValue);
      // 一次性升级迁移：若老用户停留在旧默认色（拾音金 / 早期经典蓝），自动升级为网易云经典红；
      // 主动选过其他自定义色的用户予以保留。
      if (!migrated && _legacyDefaultSeedColors.contains(loaded)) {
        _seedColor = defaultSeedColor;
        await prefs.setInt(_seedColorKey, defaultSeedColor.toARGB32());
      } else {
        _seedColor = loaded;
      }
    }
    if (!migrated) {
      await prefs.setBool(_neteaseSkinMigratedKey, true);
    }

    final storedMode = prefs.getString(_themeModeKey);
    _themeMode = switch (storedMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    _vinylCoverMode = prefs.getBool(_vinylCoverModeKey) ?? true;
    _backgroundEnabled = prefs.getBool(_bgEnabledKey) ?? false;
    _backgroundImagePath = prefs.getString(_bgImagePathKey);
    _landscapeEnabled = prefs.getBool(_landscapeEnabledKey) ?? false;
    // 首次安装（键不存在）：检测到车机则默认开启车机模式；
    // 否则默认关闭。用户手动开关过后键一定存在，永不覆盖用户选择。
    if (prefs.containsKey(_carModeEnabledKey)) {
      _carModeEnabled = prefs.getBool(_carModeEnabledKey) ?? false;
    } else {
      _carModeEnabled = _isAutomotiveDevice;
    }
    final storedFontScale = prefs.getDouble(_fontScaleKey) ?? 1.0;
    _fontScale =
        fontScaleOptions.contains(storedFontScale) ? storedFontScale : 1.0;
    final opacity = prefs.getDouble(_bgOpacityKey);
    if (opacity != null) {
      _backgroundOpacity = opacity.clamp(0.0, 0.8);
    }
    applyOrientations(AdaptiveLayout.isTabletByPlatform());
    notifyListeners();

    // 预缓存自定义背景图，避免页面切换时出现纯色闪烁
    if (_backgroundEnabled && _backgroundImagePath != null) {
      final provider = FileImage(File(_backgroundImagePath!));
      provider.resolve(ImageConfiguration.empty);
    }
  }

  /// 设置全局种子色。
  Future<void> setSeedColor(Color color) async {
    if (_seedColor == color) return;
    _seedColor = color;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_seedColorKey, color.toARGB32());
    notifyListeners();
  }

  /// 设置明暗模式（跟随系统 / 浅色 / 深色）。
  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, mode.name);
    notifyListeners();
  }

  /// 快捷切换浅色 / 深色模式（基于当前实际渲染亮度反切）。
  Future<void> toggleDarkLight(Brightness currentBrightness) {
    return setThemeMode(
      currentBrightness == Brightness.dark ? ThemeMode.light : ThemeMode.dark,
    );
  }

  /// 设置播放页默认封面形态（true = 经典黑胶唱片，false = 方形专辑封面）。
  Future<void> setVinylCoverMode(bool enabled) async {
    if (_vinylCoverMode == enabled) return;
    _vinylCoverMode = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_vinylCoverModeKey, enabled);
    notifyListeners();
  }

  /// 开启/关闭自定义背景图。
  Future<void> setBackgroundEnabled(bool enabled) async {
    if (_backgroundEnabled == enabled) return;
    _backgroundEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_bgEnabledKey, enabled);
    notifyListeners();
  }

  /// 开启/关闭横屏模式。
  Future<void> setLandscapeEnabled(bool enabled, bool isTablet) async {
    if (_landscapeEnabled == enabled) return;
    _landscapeEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_landscapeEnabledKey, enabled);
    applyOrientations(isTablet);
    notifyListeners();
  }

  /// 设置全局字体大小档位（仅接受 [fontScaleOptions] 中的值）。
  Future<void> setFontScale(double scale) async {
    final clamped = fontScaleOptions.contains(scale) ? scale : 1.0;
    if (_fontScale == clamped) return;
    _fontScale = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_fontScaleKey, clamped);
    notifyListeners();
  }

  /// 开启/关闭车机模式：横屏时启用左侧播放面板 + 顶栏布局，并放大文字。
  /// 关闭时回到普通横屏（NavigationRail），竖屏始终不受影响。
  Future<void> setCarModeEnabled(bool enabled) async {
    if (_carModeEnabled == enabled) return;
    _carModeEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_carModeEnabledKey, enabled);
    applyOrientations(AdaptiveLayout.isTabletByPlatform());
    notifyListeners();
  }

  /// 动态应用屏幕方向锁定/解锁。
  void applyOrientations(bool isTablet) {
    if (_lastAppliedIsTablet == isTablet &&
        _lastAppliedLandscapeEnabled == _landscapeEnabled &&
        _lastAppliedCarModeEnabled == _carModeEnabled) {
      return;
    }
    _lastAppliedIsTablet = isTablet;
    _lastAppliedLandscapeEnabled = _landscapeEnabled;
    _lastAppliedCarModeEnabled = _carModeEnabled;

    if (isTablet || _landscapeEnabled || _carModeEnabled) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  /// 设置背景图路径（null 表示清除）。
  Future<void> setBackgroundImagePath(String? path) async {
    _backgroundImagePath = path;
    final prefs = await SharedPreferences.getInstance();
    if (path != null) {
      await prefs.setString(_bgImagePathKey, path);
    } else {
      await prefs.remove(_bgImagePathKey);
    }
    notifyListeners();
  }

  /// 设置背景透明度（0.0 ~ 0.8，值越大背景越明显）。
  Future<void> setBackgroundOpacity(double opacity) async {
    _backgroundOpacity = opacity.clamp(0.0, 0.8);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_bgOpacityKey, _backgroundOpacity);
    notifyListeners();
  }

  /// 从相册选择图片并复制到应用永久目录。
  ///
  /// 返回是否成功设置。
  Future<bool> pickAndSetBackgroundImage() async {
    // 延迟导入避免非必要平台初始化
    final ImagePicker picker = ImagePicker();
    final xFile = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 90,
    );
    if (xFile == null) return false;

    final sourceFile = File(xFile.path);
    if (!await sourceFile.exists()) return false;

    // 复制到应用文档目录，避免临时文件被系统清理
    final docsDir = await getApplicationDocumentsDirectory();
    final ext = xFile.path.contains('.')
        ? xFile.path.substring(xFile.path.lastIndexOf('.'))
        : '.jpg';
    final permanentPath = '${docsDir.path}/bg_custom$ext';
    await sourceFile.copy(permanentPath);

    await setBackgroundImagePath(permanentPath);
    if (!_backgroundEnabled) {
      await setBackgroundEnabled(true);
    }
    return true;
  }

  /// 清除自定义背景图。
  Future<void> clearBackgroundImage() async {
    final path = _backgroundImagePath;
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
    }
    await setBackgroundImagePath(null);
    await setBackgroundEnabled(false);
  }
}

/// 预设颜色项。
class _PresetColor {
  const _PresetColor({required this.name, required this.color});

  final String name;
  final Color color;
}
