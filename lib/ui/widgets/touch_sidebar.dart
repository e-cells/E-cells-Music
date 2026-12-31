import 'package:flutter/material.dart';

import '../../config/app_config.dart';
import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import '../netease_theme_extension.dart';
import '../player/player_route.dart';
import 'artwork.dart';

/// 触屏侧栏条目描述。
class TouchSidebarItem {
  const TouchSidebarItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    this.group,
    this.badge,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String? group;
  final String? badge;
}

/// 平板/普通横屏左侧网易云经典分组树形侧栏（对齐 PC 端 `.sidebar`）。
///
/// - 展开态（≥ 720dp）：216dp 宽、`bgSidebar` 浅灰/炭黑底、右侧 0.8px 发丝线；
///   包含品牌红标、搜索胶囊、「在线音乐 / 我的音乐」分组导航（整条网易云红高亮态）、
///   「我的歌单」直达列表以及底部紧凑迷你播放器；
/// - 紧凑态（小横屏手机）：64dp 宽图标栏 + 底部小黑胶头像。
class TouchSidebar extends StatelessWidget {
  const TouchSidebar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
    required this.onSearchTap,
    required this.player,
    required this.auth,
    this.compact = false,
    this.onSettingsTap,
    this.onOpenPlaylist,
    this.onToggleTheme,
  });

  final List<TouchSidebarItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final VoidCallback onSearchTap;
  final VoidCallback? onSettingsTap;
  final ValueChanged<PlaylistSummary>? onOpenPlaylist;
  final VoidCallback? onToggleTheme;

  final PlayerController player;
  final AuthController auth;
  final bool compact;

  static const double width = 216;
  static const double compactWidth = 64;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    final topInset = MediaQuery.paddingOf(context).top;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // 按分组聚合条目，保持原有顺序与下标映射
    final groupedEntries = <Widget>[];
    String? lastGroup;
    for (final (index, item) in items.indexed) {
      if (!compact && item.group != null && item.group != lastGroup) {
        if (lastGroup != null) {
          groupedEntries.add(const SizedBox(height: 12));
        }
        groupedEntries.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 5),
            child: Text(
              item.group!,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: palette.textMuted,
              ),
            ),
          ),
        );
        lastGroup = item.group;
      }
      groupedEntries.add(
        _TouchSidebarTile(
          item: item,
          selected: index == selectedIndex,
          compact: compact,
          palette: palette,
          onTap: () => onSelect(index),
        ),
      );
    }

    return Container(
      width: compact ? compactWidth : width,
      color: palette.bgSidebar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 顶部品牌标 + 快捷明暗/设置（对齐 PC 端 topbar-brand）
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 10 : 14,
              topInset + 10,
              compact ? 10 : 10,
              8,
            ),
            child: compact
                ? Center(
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: palette.accent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: const Text(
                        '易',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  )
                : Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: palette.accent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        alignment: Alignment.center,
                        child: const Text(
                          '易',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          AppConfig.appName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                      if (onToggleTheme != null)
                        IconButton(
                          tooltip: isDark ? '切换浅色模式' : '切换深色模式',
                          visualDensity: VisualDensity.compact,
                          iconSize: 17,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 30,
                            height: 30,
                          ),
                          color: palette.textSecondary,
                          onPressed: onToggleTheme,
                          icon: Icon(
                            isDark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                          ),
                        ),
                      if (onSettingsTap != null)
                        IconButton(
                          tooltip: '设置',
                          visualDensity: VisualDensity.compact,
                          iconSize: 17,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 30,
                            height: 30,
                          ),
                          color: palette.textSecondary,
                          onPressed: onSettingsTap,
                          icon: const Icon(Icons.settings_outlined),
                        ),
                    ],
                  ),
          ),

          // 搜索入口胶囊
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 10 : 12,
              0,
              compact ? 10 : 12,
              8,
            ),
            child: compact
                ? IconButton(
                    tooltip: '搜索',
                    onPressed: onSearchTap,
                    style: IconButton.styleFrom(
                      backgroundColor: palette.bgInput,
                      side: BorderSide(
                        color: palette.borderHairline,
                        width: AppBorder.hairline,
                      ),
                    ),
                    icon: Icon(
                      Icons.search_rounded,
                      size: 19,
                      color: palette.textSecondary,
                    ),
                  )
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onSearchTap,
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: palette.bgInput,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        border: Border.all(
                          color: palette.borderHairline,
                          width: AppBorder.hairline,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.search_rounded,
                            size: 17,
                            color: palette.textMuted,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '搜索歌曲、歌手…',
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),

          // 主导航 + PC 同款「我的歌单」直达树
          Expanded(
            child: AnimatedBuilder(
              animation: auth,
              builder: (context, _) {
                final playlists = compact || onOpenPlaylist == null
                    ? const <PlaylistSummary>[]
                    : auth.createdPlaylists.take(15).toList();
                return ListView(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 8 : 10,
                    vertical: 4,
                  ),
                  children: [
                    ...groupedEntries,
                    if (playlists.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 5),
                        child: Text(
                          '我的歌单',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                      for (final pl in playlists)
                        _SidebarPlaylistTile(
                          playlist: pl,
                          palette: palette,
                          onTap: () => onOpenPlaylist!(pl),
                        ),
                    ],
                  ],
                );
              },
            ),
          ),

          // 底部迷你播放器
          SidebarMiniPlayer(player: player, auth: auth, compact: compact),
        ],
      ),
    );
  }
}

class _TouchSidebarTile extends StatelessWidget {
  const _TouchSidebarTile({
    required this.item,
    required this.selected,
    required this.palette,
    required this.onTap,
    this.compact = false,
  });

  final TouchSidebarItem item;
  final bool selected;
  final NeteasePalette palette;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final fgColor = selected ? Colors.white : palette.textPrimary;
    final iconColor = selected ? Colors.white : palette.textSecondary;
    return Tooltip(
      message: compact ? item.label : '',
      child: Semantics(
        button: true,
        selected: selected,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          excludeFromSemantics: true,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            height: 38,
            margin: const EdgeInsets.symmetric(vertical: 2),
            padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 10),
            decoration: BoxDecoration(
              color: selected ? palette.accent : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: compact
                ? Center(
                    child: Icon(
                      selected ? item.activeIcon : item.icon,
                      size: 21,
                      color: iconColor,
                    ),
                  )
                : Row(
                    children: [
                      Icon(
                        selected ? item.activeIcon : item.icon,
                        size: 18,
                        color: iconColor,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: fgColor,
                          ),
                        ),
                      ),
                      if (item.badge != null)
                        Text(
                          item.badge!,
                          style: AppTextStyles.tabular(
                            TextStyle(
                              fontSize: 11,
                              color: selected
                                  ? Colors.white.withValues(alpha: 0.85)
                                  : palette.textMuted,
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _SidebarPlaylistTile extends StatelessWidget {
  const _SidebarPlaylistTile({
    required this.playlist,
    required this.palette,
    required this.onTap,
  });

  final PlaylistSummary playlist;
  final NeteasePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isLiked = playlist.isLikedPlaylist;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          children: [
            if (isLiked)
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(5),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.favorite_rounded,
                  size: 13,
                  color: palette.accent,
                ),
              )
            else
              Artwork(
                url: playlist.coverUrl,
                size: 22,
                borderRadius: 5,
              ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                playlist.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: palette.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 侧栏底部停靠的迷你播放器：封面 + 歌名/歌手 + 上一首/播放/下一首。
class SidebarMiniPlayer extends StatelessWidget {
  const SidebarMiniPlayer({
    super.key,
    required this.player,
    required this.auth,
    this.compact = false,
  });

  final PlayerController player;
  final AuthController auth;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return ExcludeSemantics(
      excluding: isDesktopPlatform,
      child: AnimatedBuilder(
        animation: player,
        builder: (context, _) {
          final song = player.currentSong;
          if (song == null) return const SizedBox.shrink();
          if (compact) {
            return Padding(
              padding: EdgeInsets.fromLTRB(8, 4, 8, 8 + bottomInset),
              child: Tooltip(
                message: '${song.title} - ${song.artist}',
                child: InkWell(
                  onTap: () => PlayerPageRoute.open(
                    context,
                    player: player,
                    auth: auth,
                  ),
                  borderRadius: BorderRadius.circular(22),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Artwork(url: song.coverUrl, size: 42, borderRadius: 21),
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.black.withValues(alpha: 0.35),
                        ),
                        child: Icon(
                          player.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 20,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          return Padding(
            padding: EdgeInsets.fromLTRB(10, 6, 10, 10 + bottomInset),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: palette.bgSurface,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(
                  color: palette.borderHairline,
                  width: AppBorder.hairline,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: () => PlayerPageRoute.open(
                      context,
                      player: player,
                      auth: auth,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.xs),
                    child: Row(
                      children: [
                        Artwork(
                          url: song.coverUrl,
                          size: 40,
                          borderRadius: AppRadius.coverThumb,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                song.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: palette.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                song.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton(
                        tooltip: '上一首',
                        iconSize: 22,
                        visualDensity: VisualDensity.compact,
                        onPressed: player.previous,
                        icon: Icon(
                          Icons.skip_previous_rounded,
                          color: palette.textSecondary,
                        ),
                      ),
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: palette.accent,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          tooltip: player.isPlaying ? '暂停' : '播放',
                          iconSize: 20,
                          padding: EdgeInsets.zero,
                          onPressed: player.togglePlay,
                          icon: Icon(
                            player.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '下一首',
                        iconSize: 22,
                        visualDensity: VisualDensity.compact,
                        onPressed: player.next,
                        icon: Icon(
                          Icons.skip_next_rounded,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
