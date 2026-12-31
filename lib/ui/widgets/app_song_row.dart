import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../design_tokens.dart';
import '../netease_theme_extension.dart';
import 'artwork.dart';
import 'marquee_text.dart';
import 'now_playing_badge.dart';

/// 移动端网易云经典统一歌曲行（歌单 / 搜索结果 / 歌手页 / 本地 / 下载共用）。
///
/// 几何：可选左侧等宽序号（播中态转红喇叭/声波）+ 44 封面（6 圆角+发丝边）+
/// 14.5px w600 标题 + 12px 副标题（带经典 1px 描边角标）+ 右侧操作槽；
/// 播中行标题染网易云红并附极淡红晕底（`accentSoft`）。
class AppSongRow extends StatefulWidget {
  const AppSongRow({
    super.key,
    required this.song,
    required this.player,
    required this.onTap,
    this.subtitle,
    this.leading,
    this.index,
    this.trailing = const [],
    this.highlighted = false,
    this.excludeSemantics = false,
  });

  final Song song;
  final PlayerController player;
  final VoidCallback onTap;

  /// 副标题文案；为 null 时用歌手名。
  final String? subtitle;

  /// 前置槽（如多选复选框），为 null 时不占位。
  final Widget? leading;

  /// 可选 1-based 等宽行号（PC 端 `.song-table` 风格），leading 存在时让位。
  final int? index;

  /// 右侧操作槽（如更多按钮、红心）。
  final List<Widget> trailing;

  /// 高亮底（如多选中态）：10% 主色底，优先于播中态。
  final bool highlighted;
  final bool excludeSemantics;

  @override
  State<AppSongRow> createState() => _AppSongRowState();
}

class _AppSongRowState extends State<AppSongRow> {
  var _hovering = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    final colorScheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: ExcludeSemantics(
        excluding: widget.excludeSemantics,
        child: AnimatedBuilder(
          animation: widget.player,
          builder: (context, _) {
            final song = widget.song;
            final player = widget.player;
            final active = player.currentSong?.hash == song.hash;
            final activeColor = palette.accent;
            final bgColor = widget.highlighted
                ? palette.accentSoft
                : active
                    ? palette.accentSoft
                    : _hovering
                        ? palette.bgHover
                        : Colors.transparent;
            return Container(
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.sm),
                onTap: widget.onTap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Row(
                    children: [
                      if (widget.leading != null) ...[
                        widget.leading!,
                        const SizedBox(width: 8),
                      ] else if (widget.index != null) ...[
                        SizedBox(
                          width: 28,
                          child: Center(
                            child: active
                                ? NowPlayingBadge(
                                    active: true,
                                    playing: player.isPlaying,
                                    color: activeColor,
                                    size: 14,
                                  )
                                : Text(
                                    widget.index!.toString().padLeft(2, '0'),
                                    style: AppTextStyles.tabular(
                                      TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      SizedBox.square(
                        dimension: 44,
                        child: Stack(
                          children: [
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  AppRadius.coverThumb,
                                ),
                                border: Border.all(
                                  color: palette.borderHairline,
                                  width: AppBorder.hairline,
                                ),
                              ),
                              child: Artwork(
                                url: song.coverUrl,
                                size: 44,
                                borderRadius: AppRadius.coverThumb,
                              ),
                            ),
                            if (active && widget.index == null)
                              Positioned(
                                right: 2,
                                bottom: 2,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: palette.bgSurface
                                        .withValues(alpha: .94),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.all(2),
                                    child: NowPlayingBadge(
                                      active: active,
                                      playing: player.isPlaying,
                                      color: activeColor,
                                      size: 12,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            MarqueeText.text(
                              song.title,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyLarge
                                  ?.copyWith(
                                    color: active
                                        ? activeColor
                                        : palette.textPrimary,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    fontSize: 14.5,
                                  ),
                            ),
                            const SizedBox(height: 2.5),
                            _buildSongSubtitle(
                              context,
                              colorScheme,
                              palette,
                              active,
                              activeColor,
                            ),
                          ],
                        ),
                      ),
                      if (widget.trailing.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        ...widget.trailing,
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTagPill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 0.5),
      margin: const EdgeInsets.only(right: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3.5),
        border: Border.all(color: color.withValues(alpha: 0.85), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: color,
          height: 1.2,
        ),
      ),
    );
  }

  Widget _buildSongSubtitle(
    BuildContext context,
    ColorScheme colorScheme,
    NeteasePalette palette,
    bool active,
    Color activeColor,
  ) {
    final song = widget.song;
    final isUnavailable = song.isKugouUnavailable;
    bool hasWebDavMatch = false;
    try {
      if (isUnavailable && widget.player.webDavController != null) {
        hasWebDavMatch = widget.player.webDavController!.hasMatchingSong(song);
      }
    } catch (_) {}

    final baseStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 12,
          color: active
              ? activeColor.withValues(alpha: .78)
              : palette.textSecondary,
        );

    if (isUnavailable) {
      if (hasWebDavMatch) {
        return Row(
          children: [
            _buildTagPill('云盘', palette.accent),
            Expanded(
              child: Text(
                '${song.artist} · 已连接云盘音源',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: baseStyle,
              ),
            ),
          ],
        );
      } else {
        return Row(
          children: [
            _buildTagPill('下架', colorScheme.error),
            Expanded(
              child: Text(
                '${song.artist} · 暂无音源',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: baseStyle?.copyWith(color: palette.textMuted),
              ),
            ),
          ],
        );
      }
    }

    final pills = <Widget>[
      if (song.source == SongSource.webdav)
        _buildTagPill('云盘', colorScheme.tertiary),
      if (song.source == SongSource.netease)
        _buildTagPill('网易云', palette.accent),
    ];

    if (pills.isNotEmpty) {
      return Row(
        children: [
          ...pills,
          Expanded(
            child: Text(
              widget.subtitle ?? song.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: baseStyle,
            ),
          ),
        ],
      );
    }

    return Text(
      widget.subtitle ?? song.artist,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: baseStyle,
    );
  }
}

/// 歌曲行统一更多按钮：竖排 ⋮、19px、55% 次级字色、紧凑密度。
class AppSongRowMenuButton extends StatelessWidget {
  const AppSongRowMenuButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: '更多',
      visualDensity: VisualDensity.compact,
      iconSize: 19,
      color: colorScheme.onSurfaceVariant.withValues(alpha: .55),
      onPressed: onPressed,
      icon: const Icon(Icons.more_vert_rounded),
    );
  }
}
