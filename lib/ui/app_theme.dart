import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'design_tokens.dart';
import 'form_factor.dart';
import 'netease_theme_extension.dart';

class AppTheme {
  /// 网易云经典红（与 PC 端 app.css `--accent: #ec4141` 保持一致）
  static const neteaseRed = Color(0xFFEC4141);
  static const kugouBlue = Color(0xFF009AF3);
  static const ecellsOrange = Color(0xFFFF6A00);
  static const blue = Color(0xFF1478FF);
  static const gold = Color(0xFFF6A200);
  static const musicRed = Color(0xFFEC4141);

  /// 桌面形态的页面转场：三桌面平台统一为轻快 fade。
  static const Map<TargetPlatform, PageTransitionsBuilder>
      _desktopPageTransitions = <TargetPlatform, PageTransitionsBuilder>{
    TargetPlatform.windows: _FadePageTransitionsBuilder(),
    TargetPlatform.macOS: _FadePageTransitionsBuilder(),
    TargetPlatform.linux: _FadePageTransitionsBuilder(),
  };

  static ThemeData light({Color? seedColor, bool transparentBackground = false}) {
    return _theme(Brightness.light,
        seedColor: seedColor ?? neteaseRed,
        transparentBackground: transparentBackground);
  }

  static ThemeData dark({Color? seedColor, bool transparentBackground = false}) {
    return _theme(Brightness.dark,
        seedColor: seedColor ?? neteaseRed,
        transparentBackground: transparentBackground);
  }

  static ThemeData _theme(
    Brightness brightness, {
    Color seedColor = neteaseRed,
    bool transparentBackground = false,
  }) {
    final isDark = brightness == Brightness.dark;
    // 桌面形态（OS 判定）才注入桌面主题层；测试经 debugDesktopFormFactorOverride 覆盖。
    final desktop = isDesktopFormFactor;
    final palette = NeteasePalette.fromBrightness(
      brightness: brightness,
      seedColor: seedColor,
    );
    final scheme = ColorScheme.fromSeed(seedColor: seedColor, brightness: brightness)
        .copyWith(
          primary: palette.accent,
          onPrimary: Colors.white,
          primaryContainer: palette.accentSoft,
          onPrimaryContainer: palette.accent,
          secondary: neteaseRed,
          tertiary: const Color(0xFF24C768),
          surface: palette.bgSurface,
          surfaceContainerLowest: palette.bgApp,
          surfaceContainerLow: palette.bgZebra,
          surfaceContainer: palette.bgSidebar,
          surfaceContainerHigh: palette.bgHover,
          surfaceContainerHighest: palette.bgInput,
          onSurface: palette.textPrimary,
          onSurfaceVariant: palette.textSecondary,
          outline: palette.textMuted,
          outlineVariant: palette.borderHairline,
        );

    return ThemeData(
      useMaterial3: true,
      extensions: <ThemeExtension<dynamic>>[palette],
      fontFamily: defaultTargetPlatform == TargetPlatform.windows
          ? 'Microsoft YaHei UI'
          : null,
      colorScheme: scheme,
      scaffoldBackgroundColor: transparentBackground
          ? Colors.transparent
          : palette.bgApp,
      textTheme: const TextTheme(
        labelSmall: TextStyle(fontSize: 10, height: 1.2),
        bodySmall: TextStyle(fontSize: 12, height: 1.3),
        labelMedium: TextStyle(fontSize: 12, height: 1.3),
        bodyMedium: TextStyle(fontSize: 14, height: 1.4),
        labelLarge: TextStyle(fontSize: 14, height: 1.4),
        bodyLarge: TextStyle(fontSize: 16, height: 1.4),
        titleSmall: TextStyle(fontSize: 16, height: 1.4, fontWeight: FontWeight.w600),
        titleMedium: TextStyle(fontSize: 18, height: 1.4, fontWeight: FontWeight.w600),
        titleLarge: TextStyle(fontSize: 20, height: 1.4, fontWeight: FontWeight.w700),
        headlineSmall: TextStyle(fontSize: 20, height: 1.4, fontWeight: FontWeight.w700),
        headlineMedium: TextStyle(fontSize: 22, height: 1.4, fontWeight: FontWeight.w700),
        displaySmall: TextStyle(fontSize: 22, height: 1.4, fontWeight: FontWeight.w700),
      ),
      fontFamilyFallback: const [
        'Microsoft YaHei UI',
        'Microsoft YaHei',
        'SimHei',
        'PingFang SC',
        'Hiragino Sans GB',
        'Noto Sans CJK SC',
        'Noto Sans SC',
        'Source Han Sans SC',
        'Segoe UI',
        'SF Pro Display',
        'SF Pro Text',
        'Roboto',
        'Arial',
        'sans-serif',
      ],
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: transparentBackground
            ? Colors.transparent
            : palette.bgSurface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: palette.textPrimary,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: palette.textPrimary,
          letterSpacing: -0.2,
        ),
        shape: Border(
          bottom: BorderSide(
            color: palette.borderHairline,
            width: AppBorder.hairline,
          ),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: palette.borderHairline,
        thickness: AppBorder.hairline,
        space: 1,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: palette.textPrimary,
        unselectedLabelColor: palette.textSecondary,
        indicatorColor: palette.accent,
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: palette.borderHairline,
        labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
          fontSize: 14.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          highlightColor: scheme.primary.withValues(alpha: .08),
        ).copyWith(
          mouseCursor: desktop
              ? WidgetStateProperty.resolveWith<MouseCursor>(
                  (states) => states.contains(WidgetState.disabled)
                      ? SystemMouseCursors.basic
                      : SystemMouseCursors.click,
                )
              : null,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: palette.bgSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(
            color: palette.borderHairline,
            width: AppBorder.hairline,
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.bgSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
          side: BorderSide(
            color: palette.borderHairline,
            width: AppBorder.hairline,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        dragHandleColor: isDark
            ? Colors.white.withValues(alpha: .24)
            : Colors.black.withValues(alpha: .16),
        dragHandleSize: const Size(36, 4),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 42),
          backgroundColor: palette.accent,
          foregroundColor: Colors.white,
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 14,
          ),
          shape: const StadiumBorder(),
        ).copyWith(
          mouseCursor: desktop
              ? WidgetStateProperty.resolveWith<MouseCursor>(
                  (states) => states.contains(WidgetState.disabled)
                      ? SystemMouseCursors.basic
                      : SystemMouseCursors.click,
                )
              : null,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.bgInput,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(
            color: palette.borderHairline,
            width: AppBorder.hairline,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(
            color: palette.borderHairline,
            width: AppBorder.hairline,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: palette.accent, width: 1.2),
        ),
      ),
      // —— 桌面形态专属主题层 ——
      // 移动端/车机对应项为 null（= Flutter 默认），主题逐项不变。
      elevatedButtonTheme: desktop
          ? ElevatedButtonThemeData(
              style: ButtonStyle(
                mouseCursor: WidgetStateProperty.resolveWith<MouseCursor>(
                  (states) => states.contains(WidgetState.disabled)
                      ? SystemMouseCursors.basic
                      : SystemMouseCursors.click,
                ),
              ),
            )
          : null,
      outlinedButtonTheme: desktop
          ? OutlinedButtonThemeData(
              style: ButtonStyle(
                mouseCursor: WidgetStateProperty.resolveWith<MouseCursor>(
                  (states) => states.contains(WidgetState.disabled)
                      ? SystemMouseCursors.basic
                      : SystemMouseCursors.click,
                ),
              ),
            )
          : null,
      textButtonTheme: desktop
          ? TextButtonThemeData(
              style: ButtonStyle(
                mouseCursor: WidgetStateProperty.resolveWith<MouseCursor>(
                  (states) => states.contains(WidgetState.disabled)
                      ? SystemMouseCursors.basic
                      : SystemMouseCursors.click,
                ),
              ),
            )
          : null,
      listTileTheme: desktop
          ? ListTileThemeData(
              mouseCursor: WidgetStateProperty.resolveWith<MouseCursor>(
                (states) => states.contains(WidgetState.disabled)
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.click,
              ),
            )
          : null,
      switchTheme: desktop
          ? SwitchThemeData(
              mouseCursor: WidgetStateProperty.resolveWith<MouseCursor>(
                (states) => states.contains(WidgetState.disabled)
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.click,
              ),
            )
          : null,
      radioTheme: desktop
          ? RadioThemeData(
              mouseCursor: WidgetStateProperty.resolveWith<MouseCursor>(
                (states) => states.contains(WidgetState.disabled)
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.click,
              ),
            )
          : null,
      scrollbarTheme: desktop ? _desktopScrollbarTheme(scheme) : null,
      tooltipTheme: desktop
          ? const TooltipThemeData(
              waitDuration: AppDesktopTheme.tooltipWaitDuration,
            )
          : null,
      pageTransitionsTheme: desktop
          ? const PageTransitionsTheme(builders: _desktopPageTransitions)
          : null,
    );
  }

  /// 桌面细滚动条：常态半透明细条，hover 加粗加深；轨道全透明，
  /// 颜色统一由 scheme 派生（浅色主题取深字色 / 深色主题取浅字色），两套主题同构。
  static ScrollbarThemeData _desktopScrollbarTheme(ColorScheme scheme) {
    return ScrollbarThemeData(
      thickness: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.hovered)
            ? AppDesktopTheme.scrollbarHoverThickness
            : AppDesktopTheme.scrollbarThickness,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.hovered)
            ? scheme.onSurface.withValues(alpha: 0.55)
            : scheme.onSurface.withValues(alpha: 0.30),
      ),
      trackColor: const WidgetStatePropertyAll(Colors.transparent),
      trackBorderColor: const WidgetStatePropertyAll(Colors.transparent),
      radius: AppDesktopTheme.scrollbarRadius,
      crossAxisMargin: AppDesktopTheme.scrollbarCrossAxisMargin,
      mainAxisMargin: AppDesktopTheme.scrollbarMainAxisMargin,
      minThumbLength: AppDesktopTheme.scrollbarMinThumbLength,
    );
  }
}

/// 桌面轻快页面转场：纯 fade（180ms），替代移动端 Material Zoom 的缩放位移。
/// 忽略 secondaryAnimation：被覆盖页保持静止，新页在其上方淡入（标准桌面 fade）。
class _FadePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadePageTransitionsBuilder();

  @override
  Duration get transitionDuration => AppDesktopTheme.pageTransitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return FadeTransition(
      opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
      child: child,
    );
  }
}

/// 全局滚动行为定制：
/// 1. 支持鼠标、触摸板、触控等多输入设备平滑拖拽。
/// 2. 安全构建滚动条：仅在 ScrollController 存在且唯一绑定单个 ScrollPosition 时才挂载，
///    规避嵌套 NeverScrollableScrollPhysics 或 NestedScrollView 多 Tab 场景下触发
///    RawScrollbarState._debugCheckHasValidScrollPosition 断言异常导致 IDE 意外暂停。
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final controller =
        details.controller ?? PrimaryScrollController.maybeOf(context);
    if (controller == null || controller.positions.length != 1) {
      return child;
    }
    return super.buildScrollbar(context, child, details);
  }
}
