import 'dart:async' show unawaited;

import 'package:flutter/material.dart';

import '../../controllers/personal_fm_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../design_tokens.dart';
import '../netease_theme_extension.dart';
import '../player/song_tap_handler.dart';
import 'artwork.dart';
import 'marquee_text.dart';
import 'toast.dart';

/// 弹出播放队列面板（底部弹层）。
///
/// 从 MiniPlayer 抽取共享：桌面播放栏（desktop_player_bar.dart）复用同一面板，
/// 行为与原有 MiniPlayer 完全一致。
Future<void> showQueueSheet(
  BuildContext context,
  PlayerController player,
) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (sheetContext) {
      final colorScheme = Theme.of(sheetContext).colorScheme;
      final fm = PersonalFmController.ofPlayer(player);
      final listenable = fm != null
          ? Listenable.merge([player, fm])
          : player;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 头部（队列数 + 清空按钮可用态）同样监听 player / fm，
              // 私人 FM 盲盒漫游激活时隐藏待播总数，仅展示当前漫游频道。
              AnimatedBuilder(
                animation: listenable,
                builder: (context, _) {
                  final palette = sheetContext.ncPalette;
                  final isFmBlind = fm != null && fm.isFmActive;
                  if (isFmBlind) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '私人漫游 FM',
                                style: Theme.of(sheetContext)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 17,
                                    ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '盲盒漫游中 · ${fm.playingModeLabel}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: palette.accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const Spacer(),
                              TextButton(
                                onPressed: () {
                                  fm.exitFmMode();
                                  clearQueue(sheetContext, player);
                                },
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  foregroundColor: palette.textSecondary,
                                ),
                                child: const Text(
                                  '退出漫游',
                                  style: TextStyle(fontSize: 12.5),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Divider(height: 1, color: palette.borderHairline),
                        ],
                      ),
                    );
                  }

                  final modeIcon = switch (player.playbackMode) {
                    PlaybackMode.playlistLoop => Icons.repeat_rounded,
                    PlaybackMode.shuffle => Icons.shuffle_rounded,
                    PlaybackMode.singleLoop => Icons.repeat_one_rounded,
                  };
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '当前播放',
                              style: Theme.of(sheetContext)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 17,
                                  ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '(${player.queue.length})',
                              style: AppTextStyles.tabular(
                                TextStyle(
                                  fontSize: 13.5,
                                  color: palette.textMuted,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const Spacer(),
                            InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () {
                                player.cyclePlaybackMode();
                                Toast.info('已切换为${player.playbackModeLabel}');
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      modeIcon,
                                      size: 16,
                                      color: palette.textSecondary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      player.playbackModeLabel,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: palette.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              tooltip: '清空队列',
                              visualDensity: VisualDensity.compact,
                              iconSize: 19,
                              color: player.queue.length > 1
                                  ? palette.textSecondary
                                  : palette.textMuted.withValues(alpha: 0.4),
                              onPressed: player.queue.length > 1
                                  ? () => clearQueue(sheetContext, player)
                                  : null,
                              icon: const Icon(Icons.delete_outline_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Divider(height: 1, color: palette.borderHairline),
                      ],
                    ),
                  );
                },
              ),
              Flexible(
                child: AnimatedBuilder(
                  animation: listenable,
                  builder: (context, _) {
                    final isFmBlind = fm != null && fm.isFmActive;
                    if (isFmBlind) {
                      final palette = sheetContext.ncPalette;
                      final current = player.currentSong;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (current != null)
                            QueueTile(
                              song: current,
                              index: 1,
                              active: true,
                              isPlaying: player.isPlaying,
                              onTap: () => Navigator.of(sheetContext).pop(),
                            ),
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 16,
                            ),
                            decoration: BoxDecoration(
                              color: palette.bgInput,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              border: Border.all(
                                color: palette.borderHairline,
                                width: AppBorder.hairline,
                              ),
                            ),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.radio_rounded,
                                  size: 20,
                                  color: palette.textMuted,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '盲盒电台不展示待播列表',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '后续曲目随播智能推荐，可通过播放栏切歌或前往私人 FM 查看「刚听过」',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    }
                    if (player.queue.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text(
                            '播放队列为空',
                            style: Theme.of(sheetContext)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                      );
                    }
                    return ListView.separated(
                      shrinkWrap: true,
                      itemCount: player.queue.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 2),
                      itemBuilder: (context, index) {
                        final song = player.queue[index];
                        final active = isSameSong(player.currentSong, song);
                        return QueueTile(
                          song: song,
                          index: index + 1,
                          active: active,
                          isPlaying: active && player.isPlaying,
                          onTap: () {
                            // 点到当前歌只关面板不重播（对齐列表页 318eea8）
                            if (isSameSong(player.currentSong, song)) {
                              Navigator.of(sheetContext).pop();
                              return;
                            }
                            Navigator.of(sheetContext).pop();
                            player.playSong(song, queue: player.queue);
                          },
                          onDelete: player.queue.length > 1
                              ? () => removeFromQueue(sheetContext, player, index)
                              : null,
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 从队列中移除指定项（保留当前播放歌曲）。
///
/// 非当前行仅静默换队列（replaceQueue），不重载当前歌，避免删一首
/// 歌就把正在播的歌回 0 重转；删当前行才切到同位置新歌。
void removeFromQueue(
  BuildContext sheetContext,
  PlayerController player,
  int index,
) {
  final newQueue = List<Song>.of(player.queue);
  if (index < 0 || index >= newQueue.length) return;
  final removed = newQueue.removeAt(index);
  final current = player.currentSong;
  if (current == null) return;

  if (isSameSong(current, removed)) {
    // 删除的是当前播放歌曲：切到同位置的新歌
    final nextIndex = index.clamp(0, newQueue.length - 1);
    if (newQueue.isEmpty) {
      Navigator.of(sheetContext).pop();
      unawaited(player.replaceQueue([current]));
      return;
    }
    Navigator.of(sheetContext).pop();
    unawaited(player.playSong(newQueue[nextIndex], queue: newQueue));
  } else {
    // 非当前歌曲：仅更新队列，不打断播放
    unawaited(player.replaceQueue(newQueue));
  }
}

/// 清空队列（仅保留当前播放歌曲，不重载）。
void clearQueue(BuildContext sheetContext, PlayerController player) {
  final current = player.currentSong;
  if (current == null) return;
  Navigator.of(sheetContext).pop();
  unawaited(player.replaceQueue([current]));
  Toast.success('已清空播放队列');
}

class QueueTile extends StatelessWidget {
  const QueueTile({
    super.key,
    required this.song,
    required this.index,
    required this.active,
    required this.isPlaying,
    required this.onTap,
    this.onDelete,
  });

  final Song song;
  final int index;
  final bool active;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;

    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: active ? palette.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.sm),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Text(
                index.toString().padLeft(2, '0'),
                textAlign: TextAlign.center,
                style: AppTextStyles.tabular(
                  TextStyle(
                    fontSize: 12,
                    color: active ? palette.accent : palette.textMuted,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 9),
            Artwork(
              url: song.coverUrl,
              size: 38,
              borderRadius: AppRadius.coverThumb,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MarqueeText.text(
                    song.title,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: active ? palette.accent : palette.textPrimary,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 1.5),
                  Text(
                    song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: active
                              ? palette.accent.withValues(alpha: .78)
                              : palette.textSecondary,
                        ),
                  ),
                ],
              ),
            ),
            if (active)
              Icon(
                isPlaying ? Icons.equalizer_rounded : Icons.pause_rounded,
                size: 18,
                color: palette.accent,
              ),
            if (onDelete != null) ...[
              const SizedBox(width: 6),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: onDelete,
                visualDensity: VisualDensity.compact,
                tooltip: '从队列移除',
                color: palette.textMuted,
                constraints: const BoxConstraints(),
                padding: EdgeInsets.zero,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
