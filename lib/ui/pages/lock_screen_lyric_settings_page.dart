import 'dart:io';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../services/lock_screen_lyric_service.dart';

/// Android 锁屏歌词设置页：支持自定义锁屏界面样式、字体大小、高亮颜色、
/// 对齐方式与译文显示，顶部提供所见即所得的迷你实时锁屏预览卡片。
class LockScreenLyricSettingsPage extends StatefulWidget {
  const LockScreenLyricSettingsPage({super.key, required this.player});

  final PlayerController player;

  @override
  State<LockScreenLyricSettingsPage> createState() =>
      _LockScreenLyricSettingsPageState();
}

class _LockScreenLyricSettingsPageState
    extends State<LockScreenLyricSettingsPage> {
  late LockScreenLyricSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = widget.player.lockScreenLyricSettings;
    widget.player.addListener(_syncFromPlayer);
  }

  @override
  void dispose() {
    widget.player.removeListener(_syncFromPlayer);
    super.dispose();
  }

  void _syncFromPlayer() {
    final next = widget.player.lockScreenLyricSettings;
    if (next == _settings) return;
    setState(() => _settings = next);
  }

  void _update(
    LockScreenLyricSettings Function(LockScreenLyricSettings s) fn,
  ) {
    setState(() => _settings = fn(_settings));
    widget.player.updateLockScreenLyricSettings(_settings);
  }

  void _resetToDefaults() {
    _update((s) => s.withDefaults());
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('锁屏歌词设置'),
        actions: [
          TextButton.icon(
            onPressed: _resetToDefaults,
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: const Text('恢复默认'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
            children: [
              _LockScreenPreviewCard(
                settings: _settings,
                songTitle: widget.player.currentSong?.title ?? '晴天',
                songArtist: widget.player.currentSong?.artist ?? '周杰伦',
                coverUrl: widget.player.currentSong?.coverUrl,
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  key: const Key('btn_lock_screen_full_preview'),
                  onPressed: () => widget.player.previewLockScreenLyrics(),
                  icon: const Icon(Icons.visibility_rounded, size: 18),
                  label: const Text('全屏预览锁屏效果'),
                ),
              ),
              const SizedBox(height: 16),
              _buildStyleAndAppearanceSection(context, colorScheme),
              const SizedBox(height: 16),
              _buildTipCard(context, colorScheme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStyleAndAppearanceSection(
    BuildContext context,
    ColorScheme colorScheme,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionHeader(title: '样式与外观'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _SegmentTile<String>(
              key: const Key('segment_lock_screen_style'),
              icon: Icons.style_rounded,
              iconColor: colorScheme.primary,
              title: '锁屏样式',
              selected: _settings.style,
              segments: const [
                ButtonSegment(
                  value: LockScreenLyricStyle.classic,
                  label: Text('经典滚动'),
                ),
                ButtonSegment(
                  value: LockScreenLyricStyle.vinyl,
                  label: Text('唱片封面'),
                ),
                ButtonSegment(
                  value: LockScreenLyricStyle.minimal,
                  label: Text('极简纯黑'),
                ),
              ],
              onChanged: (v) => _update((s) => s.copyWith(style: v)),
            ),
            _SettingsDivider(),
            _SliderTile(
              key: const Key('slider_lock_screen_font_size'),
              icon: Icons.format_size_rounded,
              iconColor: colorScheme.primary,
              title: '字体大小',
              value: _settings.fontSize,
              min: LockScreenLyricSettings.fontSizeMin,
              max: LockScreenLyricSettings.fontSizeMax,
              divisions: (LockScreenLyricSettings.fontSizeMax -
                      LockScreenLyricSettings.fontSizeMin)
                  .round(),
              label: '${_settings.fontSize.round()}sp',
              onChanged: (v) =>
                  _update((s) => s.copyWith(fontSize: v.roundToDouble())),
            ),
            _SettingsDivider(),
            _ColorPaletteRow(
              icon: Icons.palette_rounded,
              iconColor: colorScheme.primary,
              title: '高亮颜色',
              palette: LockScreenLyricSettings.highlightPalette,
              selectedIndex: _settings.highlightColorIndex,
              onSelected: (index) =>
                  _update((s) => s.copyWith(highlightColorIndex: index)),
            ),
            _SettingsDivider(),
            _SegmentTile<String>(
              key: const Key('segment_lock_screen_alignment'),
              icon: Icons.format_align_center_rounded,
              iconColor: colorScheme.primary,
              title: '歌词对齐',
              selected: _settings.alignment,
              segments: const [
                ButtonSegment(
                  value: LockScreenLyricAlignment.center,
                  label: Text('居中'),
                ),
                ButtonSegment(
                  value: LockScreenLyricAlignment.left,
                  label: Text('左对齐'),
                ),
              ],
              onChanged: (v) => _update((s) => s.copyWith(alignment: v)),
            ),
            _SettingsDivider(),
            _SwitchTile(
              key: const Key('switch_lock_screen_translation'),
              icon: Icons.translate_rounded,
              iconColor: colorScheme.primary,
              title: '显示歌词翻译',
              subtitle: '歌曲包含译文时在对应歌词下方同步展示',
              value: _settings.showTranslation,
              onChanged: (v) => _update((s) => s.copyWith(showTranslation: v)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTipCard(BuildContext context, ColorScheme colorScheme) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '仅在播放音乐时锁屏才会弹出锁屏歌词，暂停时不打扰；右滑即可关闭锁屏页。'
              '若同时开启桌面歌词，锁屏页显示期间会自动隐藏桌面悬浮窗防遮挡。'
              '部分国产系统（小米、华为、OPPO、vivo 等）还需在系统应用权限中允许'
              '「锁屏显示」与「后台弹出界面」。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 迷你实时锁屏预览卡片：根据当前样式、字号、高亮色、对齐和译文设置实时渲染。
class _LockScreenPreviewCard extends StatelessWidget {
  const _LockScreenPreviewCard({
    required this.settings,
    required this.songTitle,
    required this.songArtist,
    this.coverUrl,
  });

  final LockScreenLyricSettings settings;
  final String songTitle;
  final String songArtist;
  final String? coverUrl;

  Widget _buildVinylCoverContent() {
    const fallback = Icon(
      Icons.music_note_rounded,
      color: Colors.white70,
      size: 20,
    );
    final raw = coverUrl?.trim();
    if (raw == null || raw.isEmpty) return fallback;
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      return ClipOval(
        child: Image.network(
          raw,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    }
    final filePath = raw.startsWith('file://') ? raw.substring(7) : raw;
    final file = File(filePath);
    if (!file.existsSync()) return fallback;
    return ClipOval(
      child: Image.file(
        file,
        width: 48,
        height: 48,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMinimal = settings.style == LockScreenLyricStyle.minimal;
    final isVinyl = settings.style == LockScreenLyricStyle.vinyl;
    final isLeft = settings.alignment == LockScreenLyricAlignment.left;
    final highlightColor = Color(settings.highlightColorValue);
    // 按迷你卡片比例缩放字号，让 16sp~32sp 的变化直观可见。
    final previewHighlightSize = (settings.fontSize * 0.62).clamp(11.0, 20.0);
    final previewNormalSize = (previewHighlightSize * 0.76).clamp(9.5, 15.0);
    final previewTransSize = (previewHighlightSize * 0.66).clamp(8.5, 13.0);

    return Container(
      height: 236,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: isMinimal ? Colors.black : const Color(0xFF141824),
        gradient: isMinimal
            ? null
            : const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF1E293B),
                  Color(0xFF0F172A),
                  Color(0xFF1E1B2E),
                ],
              ),
        border: Border.all(
          color: Theme.of(context)
              .colorScheme
              .outlineVariant
              .withValues(alpha: 0.35),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment:
            isMinimal ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: isMinimal
                ? MainAxisAlignment.spaceBetween
                : MainAxisAlignment.center,
            children: [
              Column(
                crossAxisAlignment: isMinimal
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  Text(
                    '12:30',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: isVinyl ? 22 : 28,
                      fontWeight: FontWeight.w300,
                      height: 1.05,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$songTitle · $songArtist',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.68),
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ),
              if (isMinimal)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'OLED 纯黑',
                    style: TextStyle(color: Colors.white70, fontSize: 10),
                  ),
                ),
            ],
          ),
          if (isVinyl) ...[
            const SizedBox(height: 8),
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const RadialGradient(
                  colors: [Color(0xFF475569), Color(0xFF0F172A)],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.25),
                  width: 2,
                ),
              ),
              child: _buildVinylCoverContent(),
            ),
          ],
          const SizedBox(height: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: isLeft
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                if (!isVinyl)
                  Text(
                    '故事的小黄花 从出生那年就飘着',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: isLeft ? TextAlign.left : TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.42),
                      fontSize: previewNormalSize,
                    ),
                  ),
                const SizedBox(height: 4),
                Text(
                  '吹着前奏望着天空 我想起花瓣试着掉落',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: isLeft ? TextAlign.left : TextAlign.center,
                  style: TextStyle(
                    color: highlightColor,
                    fontSize: previewHighlightSize,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (settings.showTranslation) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Looking up at the sky as the prelude plays',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: isLeft ? TextAlign.left : TextAlign.center,
                    style: TextStyle(
                      color: highlightColor.withValues(alpha: 0.72),
                      fontSize: previewTransSize,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  '为你翘课的那一天 花落的那一天',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: isLeft ? TextAlign.left : TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.42),
                    fontSize: previewNormalSize,
                  ),
                ),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.skip_previous_rounded,
                color: Colors.white.withValues(alpha: 0.8),
                size: 18,
              ),
              const SizedBox(width: 18),
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.18),
                ),
                child: const Icon(
                  Icons.pause_rounded,
                  color: Colors.white,
                  size: 16,
                ),
              ),
              const SizedBox(width: 18),
              Icon(
                Icons.skip_next_rounded,
                color: Colors.white.withValues(alpha: 0.8),
                size: 18,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Column(children: children),
      ),
    );
  }
}

class _SettingsDivider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      indent: 48,
      color:
          Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .4),
    );
  }
}

class _SliderTile extends StatelessWidget {
  const _SliderTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.onChanged,
    this.divisions,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final double value;
  final double min;
  final double max;
  final String label;
  final ValueChanged<double> onChanged;
  final int? divisions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        height: 46,
        child: Row(
          children: [
            Icon(icon, size: 20, color: iconColor),
            const SizedBox(width: 12),
            Text(
              title,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 13,
                  ),
                ),
                child: Slider(
                  value: value.clamp(min, max),
                  min: min,
                  max: max,
                  divisions: divisions,
                  onChanged: onChanged,
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 44,
              child: Text(
                label,
                textAlign: TextAlign.right,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SwitchTile extends StatelessWidget {
  const _SwitchTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Icon(icon, size: 20, color: iconColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _SegmentTile<T> extends StatelessWidget {
  const _SegmentTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.selected,
    required this.segments,
    required this.onChanged,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final T selected;
  final List<ButtonSegment<T>> segments;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final titleRow = Row(
      children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(width: 12),
        Text(
          title,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
    final segmentButton = SegmentedButton<T>(
      showSelectedIcon: false,
      segments: segments,
      selected: {selected},
      onSelectionChanged: (newSet) {
        if (newSet.isNotEmpty) {
          onChanged(newSet.first);
        }
      },
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: WidgetStatePropertyAll(Size(0, 32)),
        padding: WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 10),
        ),
        textStyle: WidgetStatePropertyAll(
          TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 420) {
            return Row(
              children: [
                titleRow,
                const Spacer(),
                segmentButton,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              titleRow,
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: segmentButton),
            ],
          );
        },
      ),
    );
  }
}

class _ColorPaletteRow extends StatelessWidget {
  const _ColorPaletteRow({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.palette,
    required this.selectedIndex,
    required this.onSelected,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final List<int> palette;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(icon, size: 20, color: iconColor),
          const SizedBox(width: 12),
          Text(
            title,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < palette.length; i++) ...[
                InkWell(
                  key: ValueKey('lock_palette_${palette[i]}'),
                  onTap: () => onSelected(i),
                  borderRadius: BorderRadius.circular(11),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: Color(palette[i]),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: i == selectedIndex
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.outlineVariant,
                        width: i == selectedIndex ? 2.5 : 1,
                      ),
                    ),
                  ),
                ),
                if (i != palette.length - 1) const SizedBox(width: 10),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
