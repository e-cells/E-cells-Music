import 'package:flutter/material.dart';

/// 网易云经典风格（对齐 PC 端 app.css）语义色板 ThemeExtension。
///
/// 统一提供浅色/深色炭黑层级、1px 发丝边框、三级文字色与强调柔光色，
/// 避免各页面散落硬编码颜色，保证全应用明暗切换一致。
@immutable
class NeteasePalette extends ThemeExtension<NeteasePalette> {
  const NeteasePalette({
    required this.bgApp,
    required this.bgSidebar,
    required this.bgSurface,
    required this.bgHover,
    required this.bgZebra,
    required this.bgInput,
    required this.borderHairline,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentHover,
    required this.accentSoft,
    required this.toastBg,
    required this.vinylOuter,
    required this.vinylGroove,
  });

  /// 页面底色（PC: --bg-app）
  final Color bgApp;

  /// 侧栏与次级容器底色（PC: --bg-sidebar）
  final Color bgSidebar;

  /// 主卡片、导航栏、抽屉实底（PC: --bg-surface）
  final Color bgSurface;

  /// 按压 / 悬停底色（PC: --bg-hover）
  final Color bgHover;

  /// 列表隔行淡底（PC: --bg-zebra）
  final Color bgZebra;

  /// 搜索框 / 输入框底色（PC: --bg-input）
  final Color bgInput;

  /// 0.8~1px 发丝边框与分隔线（PC: --border）
  final Color borderHairline;

  /// 主文字色（PC: --text-primary）
  final Color textPrimary;

  /// 次级文字色（PC: --text-secondary）
  final Color textSecondary;

  /// 弱辅助文字与序号/时长色（PC: --text-muted）
  final Color textMuted;

  /// 品牌强调色（默认网易云红 #EC4141）
  final Color accent;

  /// 强调色按压态
  final Color accentHover;

  /// 强调色 10%~16% 柔光底（播中行 / 选中胶囊）
  final Color accentSoft;

  /// Toast 悬浮胶囊底色
  final Color toastBg;

  /// 黑胶唱片外缘底色
  final Color vinylOuter;

  /// 黑胶唱片纹路色
  final Color vinylGroove;

  static NeteasePalette fromBrightness({
    required Brightness brightness,
    required Color seedColor,
  }) {
    final isDark = brightness == Brightness.dark;
    // 默认网易红在深色模式下对齐 PC 端深色主题强调色 #F05555，保持高辨识度。
    final accent = isDark
        ? (seedColor == const Color(0xFFEC4141)
              ? const Color(0xFFF05555)
              : (Color.lerp(seedColor, Colors.white, 0.12) ?? seedColor))
        : seedColor;
    final accentHover = Color.lerp(accent, Colors.black, 0.10) ?? accent;

    if (isDark) {
      return NeteasePalette(
        bgApp: const Color(0xFF161618),
        bgSidebar: const Color(0xFF1B1B1E),
        bgSurface: const Color(0xFF202024),
        bgHover: const Color(0xFF2A2A30),
        bgZebra: const Color(0xFF1D1D21),
        bgInput: const Color(0xFF28282E),
        borderHairline: const Color(0xFF2E2E34),
        textPrimary: const Color(0xFFF2F2F5),
        textSecondary: const Color(0xFFA1A1AA),
        textMuted: const Color(0xFF71717A),
        accent: accent,
        accentHover: accentHover,
        accentSoft: accent.withValues(alpha: 0.16),
        toastBg: const Color(0xFF2A2A30),
        vinylOuter: const Color(0xFF121215),
        vinylGroove: const Color(0xFF26262B),
      );
    }

    return NeteasePalette(
      bgApp: const Color(0xFFF5F5F7),
      bgSidebar: const Color(0xFFF0F0F3),
      bgSurface: const Color(0xFFFFFFFF),
      bgHover: const Color(0xFFECECF0),
      bgZebra: const Color(0xFFFAFAFC),
      bgInput: const Color(0xFFECECF0),
      borderHairline: const Color(0xFFE5E5E7),
      textPrimary: const Color(0xFF1D1D1F),
      textSecondary: const Color(0xFF6E6E73),
      textMuted: const Color(0xFF98989F),
      accent: accent,
      accentHover: accentHover,
      accentSoft: accent.withValues(alpha: 0.10),
      toastBg: const Color(0xFF1D1D1F),
      vinylOuter: const Color(0xFF111114),
      vinylGroove: const Color(0xFF26262A),
    );
  }

  @override
  NeteasePalette copyWith({
    Color? bgApp,
    Color? bgSidebar,
    Color? bgSurface,
    Color? bgHover,
    Color? bgZebra,
    Color? bgInput,
    Color? borderHairline,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentHover,
    Color? accentSoft,
    Color? toastBg,
    Color? vinylOuter,
    Color? vinylGroove,
  }) {
    return NeteasePalette(
      bgApp: bgApp ?? this.bgApp,
      bgSidebar: bgSidebar ?? this.bgSidebar,
      bgSurface: bgSurface ?? this.bgSurface,
      bgHover: bgHover ?? this.bgHover,
      bgZebra: bgZebra ?? this.bgZebra,
      bgInput: bgInput ?? this.bgInput,
      borderHairline: borderHairline ?? this.borderHairline,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentHover: accentHover ?? this.accentHover,
      accentSoft: accentSoft ?? this.accentSoft,
      toastBg: toastBg ?? this.toastBg,
      vinylOuter: vinylOuter ?? this.vinylOuter,
      vinylGroove: vinylGroove ?? this.vinylGroove,
    );
  }

  @override
  NeteasePalette lerp(ThemeExtension<NeteasePalette>? other, double t) {
    if (other is! NeteasePalette) return this;
    return NeteasePalette(
      bgApp: Color.lerp(bgApp, other.bgApp, t) ?? bgApp,
      bgSidebar: Color.lerp(bgSidebar, other.bgSidebar, t) ?? bgSidebar,
      bgSurface: Color.lerp(bgSurface, other.bgSurface, t) ?? bgSurface,
      bgHover: Color.lerp(bgHover, other.bgHover, t) ?? bgHover,
      bgZebra: Color.lerp(bgZebra, other.bgZebra, t) ?? bgZebra,
      bgInput: Color.lerp(bgInput, other.bgInput, t) ?? bgInput,
      borderHairline:
          Color.lerp(borderHairline, other.borderHairline, t) ?? borderHairline,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary:
          Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      textMuted: Color.lerp(textMuted, other.textMuted, t) ?? textMuted,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      accentHover: Color.lerp(accentHover, other.accentHover, t) ?? accentHover,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t) ?? accentSoft,
      toastBg: Color.lerp(toastBg, other.toastBg, t) ?? toastBg,
      vinylOuter: Color.lerp(vinylOuter, other.vinylOuter, t) ?? vinylOuter,
      vinylGroove: Color.lerp(vinylGroove, other.vinylGroove, t) ?? vinylGroove,
    );
  }
}

/// 等宽数字（tabular-nums）排版工具，对齐 PC 端 `.tabular`。
abstract final class AppTextStyles {
  static const List<FontFeature> tabularFeatures = [
    FontFeature.tabularFigures(),
  ];

  static TextStyle tabular(TextStyle base) {
    return base.copyWith(fontFeatures: tabularFeatures);
  }
}

extension NeteasePaletteContext on BuildContext {
  /// 读取当前网易云语义色板；测试环境未注入 ThemeExtension 时安全兜底。
  NeteasePalette get ncPalette {
    final theme = Theme.of(this);
    return theme.extension<NeteasePalette>() ??
        NeteasePalette.fromBrightness(
          brightness: theme.brightness,
          seedColor: theme.colorScheme.primary,
        );
  }
}
