import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../form_factor.dart';
import 'netease_mini_player_bar.dart';

/// 迷你播放条本体（网易云经典全宽吸底黑胶条）。
///
/// 页面挂载请使用 [MiniPlayerSlot]——它负责「桌面形态不显示」的门控，
/// 避免 PC 端内容区底部与常驻 `DesktopPlayerBar` 叠出上下两条播放栏。
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({
    super.key,
    required this.player,
    required this.auth,
    this.includeBottomSafeArea = true,
  });

  final PlayerController player;
  final AuthController auth;
  final bool includeBottomSafeArea;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width > size.height;
    // 仅车机模式隐藏（由左侧播放面板替代）；普通横屏与竖屏统一显示吸底黑胶条。
    if (isLandscape && ThemeController.instance.carModeEnabled) {
      return const SizedBox.shrink();
    }

    return NeteaseMiniPlayerBar(
      player: player,
      auth: auth,
      includeBottomSafeArea: includeBottomSafeArea,
    );
  }
}

/// 迷你播放条的统一挂载点：门控「桌面形态不挂载」。
class MiniPlayerSlot extends StatelessWidget {
  const MiniPlayerSlot({
    super.key,
    required this.player,
    required this.auth,
    this.includeBottomSafeArea = true,
  });

  final PlayerController player;
  final AuthController auth;
  final bool includeBottomSafeArea;

  @override
  Widget build(BuildContext context) {
    if (isDesktopFormFactor) {
      return const SizedBox.shrink();
    }
    return MiniPlayer(
      player: player,
      auth: auth,
      includeBottomSafeArea: includeBottomSafeArea,
    );
  }
}
