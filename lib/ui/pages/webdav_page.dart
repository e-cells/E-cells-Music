import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/webdav_controller.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../widgets/artwork.dart';
import '../widgets/mini_player.dart';
import '../widgets/toast.dart';
import 'playlist_detail_page.dart';
import 'webdav_settings_page.dart';

/// WebDAV 音乐管理与子文件夹歌单主界面。
class WebDavPage extends StatefulWidget {
  const WebDavPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.controller,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final WebDavController controller;

  @override
  State<WebDavPage> createState() => _WebDavPageState();
}

class _WebDavPageState extends State<WebDavPage> {
  // 当前在界面上展开预览歌曲的子文件夹路径
  String? _expandedFolderPath;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WebDavSettingsPage(controller: widget.controller),
      ),
    );
  }

  void _openFolderPlaylist(WebDavFolderPlaylist folder) {
    widget.controller.prefetchFolderCovers(folder);
    final summary = PlaylistSummary(
      id: 'webdav:${folder.folderPath}',
      title: folder.folderName,
      songCount: folder.songs.length,
      type: 0,
      source: 1,
    );

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlaylistDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          playlist: summary,
        ),
      ),
    );
  }

  void _playAllInFolder(WebDavFolderPlaylist folder) {
    if (folder.songs.isEmpty) {
      Toast.show('该文件夹内暂无音频歌曲');
      return;
    }
    widget.player.playSong(
      folder.songs.first,
      queue: List<Song>.of(folder.songs),
    );
    Toast.show('开始播放「${folder.folderName}」全部歌曲');
  }

  void _playSingleSong(Song song, List<Song> folderSongs) {
    widget.player.playSong(song, queue: List<Song>.of(folderSongs));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final controller = widget.controller;
    final config = controller.config;
    final playlists = controller.playlists;

    return Scaffold(
      appBar: AppBar(
        title: const Text('WebDAV 音源'),
        centerTitle: true,
        actions: [
          if (controller.isSyncing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.sync_rounded),
              tooltip: '重新扫描主目录',
              onPressed: () async {
                Toast.show('正在扫描 WebDAV 主目录...');
                await controller.sync();
                if (mounted && controller.syncError == null) {
                  Toast.show('扫描完成，已更新歌单');
                }
              },
            ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'WebDAV 设置',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Stack(
        children: [
          CustomScrollView(
            slivers: [
              // 1. 顶部服务器与主目录概览卡片
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Card(
                    elevation: 0,
                    color: isDark
                        ? colorScheme.surfaceContainer
                        : colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: colorScheme.outlineVariant.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: config.isConfigured
                                      ? colorScheme.primaryContainer
                                      : colorScheme.errorContainer,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  config.isConfigured
                                      ? Icons.cloud_done_rounded
                                      : Icons.cloud_off_rounded,
                                  color: config.isConfigured
                                      ? colorScheme.onPrimaryContainer
                                      : colorScheme.onErrorContainer,
                                  size: 24,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      config.isConfigured ? '已连接 WebDAV' : '未配置 WebDAV',
                                      style: theme.textTheme.titleMedium?.copyWith(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      config.isConfigured
                                          ? config.normalizedServerUrl
                                          : '点击右上角设置配置服务器',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              FilledButton.tonal(
                                onPressed: _openSettings,
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                child: Text(config.isConfigured ? '配置' : '立即设置'),
                              ),
                            ],
                          ),
                          if (config.isConfigured) ...[
                            const SizedBox(height: 12),
                            const Divider(height: 1),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.folder_special_rounded,
                                      size: 16,
                                      color: colorScheme.primary,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '主目录: ${config.normalizedRootPath}',
                                      style: theme.textTheme.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                                Text(
                                  '共 ${playlists.length} 个歌单 · ${controller.allSongs.length} 首歌',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // 2. 错误提示条
              if (controller.syncError != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.errorContainer.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline_rounded,
                              color: colorScheme.error, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              controller.syncError!,
                              style: TextStyle(color: colorScheme.onErrorContainer),
                            ),
                          ),
                          TextButton(
                            onPressed: () => controller.sync(),
                            child: const Text('重试'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 3. 子文件夹分类歌单标题栏
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '按子文件夹分类的歌单 (${playlists.length})',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (playlists.isNotEmpty)
                        Text(
                          '子文件夹名称 = 歌单名',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // 4. 空状态
              if (!config.isConfigured)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_queue_rounded,
                          size: 64,
                          color: colorScheme.outline.withValues(alpha: 0.6),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '尚未配置 WebDAV 服务器',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '配置后可自动将主目录下各子文件夹添加为独立歌单',
                          style: TextStyle(color: colorScheme.outline),
                        ),
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed: _openSettings,
                          icon: const Icon(Icons.add_link_rounded),
                          label: const Text('配置 WebDAV'),
                        ),
                      ],
                    ),
                  ),
                )
              else if (playlists.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: controller.isSyncing
                        ? const Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 16),
                              Text('正在扫描主目录下子文件夹...'),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.folder_open_rounded,
                                size: 64,
                                color: colorScheme.outline.withValues(alpha: 0.6),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                '主目录下未发现子文件夹或音频',
                                style: theme.textTheme.titleMedium,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '当前主目录: ${config.normalizedRootPath}',
                                style: TextStyle(color: colorScheme.outline),
                              ),
                              const SizedBox(height: 20),
                              FilledButton.tonalIcon(
                                onPressed: () => controller.sync(),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('重新扫描'),
                              ),
                            ],
                          ),
                  ),
                )
              else
                // 5. 歌单列表：展示每个子文件夹，支持直接在界面听里面的歌曲
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final folder = playlists[index];
                        final isExpanded = _expandedFolderPath == folder.folderPath;

                        return Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          elevation: 0,
                          color: isDark
                              ? colorScheme.surfaceContainerLow
                              : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(
                              color: isExpanded
                                  ? colorScheme.primary.withValues(alpha: 0.5)
                                  : colorScheme.outlineVariant.withValues(alpha: 0.25),
                              width: isExpanded ? 1.5 : 1,
                            ),
                          ),
                          child: Column(
                            children: [
                              // 歌单概览行
                              InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: () => _openFolderPlaylist(folder),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Row(
                                    children: [
                                      // 歌单/文件夹图标
                                      Container(
                                        width: 52,
                                        height: 52,
                                        decoration: BoxDecoration(
                                          color: colorScheme.primaryContainer
                                              .withValues(alpha: 0.7),
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                        child: Center(
                                          child: Icon(
                                            Icons.library_music_rounded,
                                            color: colorScheme.primary,
                                            size: 26,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 14),
                                      // 歌单名与信息
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              folder.folderName,
                                              style: theme.textTheme.titleMedium?.copyWith(
                                                fontWeight: FontWeight.bold,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '${folder.songCount} 首歌曲 · ${folder.folderPath}',
                                              style: theme.textTheme.bodySmall?.copyWith(
                                                color: colorScheme.onSurfaceVariant,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                      // 展开/收起直接听歌
                                      IconButton(
                                        icon: Icon(
                                          isExpanded
                                              ? Icons.keyboard_arrow_up_rounded
                                              : Icons.keyboard_arrow_down_rounded,
                                        ),
                                        tooltip: isExpanded ? '收起歌曲列表' : '展开直接听歌',
                                        onPressed: () {
                                          setState(() {
                                            if (_expandedFolderPath == folder.folderPath) {
                                              _expandedFolderPath = null;
                                            } else {
                                              _expandedFolderPath = folder.folderPath;
                                              widget.controller.prefetchFolderCovers(folder);
                                            }
                                          });
                                        },
                                      ),
                                      // 快速播放按钮
                                      IconButton.filledTonal(
                                        icon: const Icon(Icons.play_arrow_rounded),
                                        tooltip: '播放全部',
                                        onPressed: () => _playAllInFolder(folder),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                              // 展开展示该子文件夹内的歌曲列表（支持直接在 WebDAV 界面中听歌）
                              if (isExpanded) ...[
                                const Divider(height: 1),
                                if (folder.songs.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Text('文件夹内无音频文件'),
                                  )
                                else
                                  ListView.builder(
                                    shrinkWrap: true,
                                    physics: const NeverScrollableScrollPhysics(),
                                    itemCount: folder.songs.length,
                                    itemBuilder: (ctx, songIdx) {
                                      final song = folder.songs[songIdx];
                                      final isCurrentPlaying =
                                          widget.player.currentSong?.hash == song.hash;

                                      return ListTile(
                                        dense: true,
                                        leading: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            SizedBox(
                                              width: 20,
                                              child: Text(
                                                '${songIdx + 1}',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: isCurrentPlaying
                                                      ? colorScheme.primary
                                                      : colorScheme.outline,
                                                  fontWeight: isCurrentPlaying
                                                      ? FontWeight.bold
                                                      : FontWeight.normal,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            ClipRRect(
                                              borderRadius: BorderRadius.circular(6),
                                              child: Stack(
                                                alignment: Alignment.center,
                                                children: [
                                                  Artwork(
                                                    url: song.coverUrl,
                                                    size: 40,
                                                    borderRadius: 6,
                                                  ),
                                                  if (isCurrentPlaying)
                                                    Container(
                                                      width: 40,
                                                      height: 40,
                                                      color: Colors.black.withValues(alpha: 0.35),
                                                      child: const Icon(
                                                        Icons.equalizer_rounded,
                                                        color: Colors.white,
                                                        size: 20,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                        title: Text(
                                          song.title,
                                          style: TextStyle(
                                            fontWeight: isCurrentPlaying
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                            color: isCurrentPlaying
                                                ? colorScheme.primary
                                                : null,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text(
                                          song.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            // 收藏红心
                                            IconButton(
                                              icon: Icon(
                                                widget.auth.isLiked(song) ||
                                                        controller.isLiked(song)
                                                    ? Icons.favorite_rounded
                                                    : Icons.favorite_border_rounded,
                                                color: widget.auth.isLiked(song) ||
                                                        controller.isLiked(song)
                                                    ? Colors.redAccent
                                                    : null,
                                                size: 20,
                                              ),
                                              onPressed: () async {
                                                await widget.auth.toggleLike(song);
                                                                                              },
                                            ),
                                            // 播放图标
                                            IconButton(
                                              icon: Icon(
                                                isCurrentPlaying && widget.player.isPlaying
                                                    ? Icons.pause_circle_filled_rounded
                                                    : Icons.play_circle_fill_rounded,
                                                color: colorScheme.primary,
                                              ),
                                              onPressed: () {
                                                if (isCurrentPlaying) {
                                                  widget.player.togglePlay();
                                                } else {
                                                  _playSingleSong(song, folder.songs);
                                                }
                                              },
                                            ),
                                          ],
                                        ),
                                        onTap: () => _playSingleSong(song, folder.songs),
                                      );
                                    },
                                  ),
                              ],
                            ],
                          ),
                        );
                      },
                      childCount: playlists.length,
                    ),
                  ),
                ),

              // 底部安全留白，避免内容被 MiniPlayer 遮挡
              const SliverToBoxAdapter(child: SizedBox(height: 120)),
            ],
          ),

          // 悬浮 MiniPlayer
          Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(
              player: widget.player,
              auth: widget.auth,
            ),
          ),
        ],
      ),
    );
  }
}
