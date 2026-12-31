import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/auth_controller.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../../services/playback_stats_service.dart';
import '../../services/vip_background_task.dart';
import '../design_tokens.dart';
import '../netease_theme_extension.dart';
import '../widgets/app_dialog.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';
import 'login_page.dart';

/// 用户中心页面（对齐 PC 端 UserCenterView）：
/// - 个人资料名片卡（头像、VIP 徽章、可复制 ID、4 项核心数据）
/// - 会员等级与权益明细卡（分项有效期与剩余天数）
/// - 每日签到与本月签到日历卡（当月日期网格、立即签到/升级、自动签到开关）
/// - 多账号管理卡（切换、移除、登录新账号、退出登录）
class UserCenterPage extends StatefulWidget {
  const UserCenterPage({
    super.key,
    required this.api,
    required this.auth,
  });

  final MusicApi api;
  final AuthController auth;

  static Future<void> open(
    BuildContext context, {
    required MusicApi api,
    required AuthController auth,
  }) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => UserCenterPage(api: api, auth: auth),
      ),
    );
  }

  @override
  State<UserCenterPage> createState() => _UserCenterPageState();
}

class _UserCenterPageState extends State<UserCenterPage> {
  final PlaybackStatsService _statsService = PlaybackStatsService();
  PlaybackStats _stats = const PlaybackStats();
  VipReceiveHistory? _vipHistory;
  bool _refreshing = false;
  String? _switchingUid;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExtraData());
  }

  Future<void> _loadExtraData() async {
    final results = await Future.wait([
      _statsService.getStats().catchError((Object _) => const PlaybackStats()),
      widget.api
          .vipReceiveHistory()
          .then<VipReceiveHistory?>((v) => v)
          .catchError((Object _) => null),
    ]);
    if (!mounted) return;
    setState(() {
      _stats = results[0] as PlaybackStats;
      _vipHistory = results[1] as VipReceiveHistory?;
    });
  }

  Future<void> _handleRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await Future.wait([
        widget.auth.refreshProfile(silent: true),
        _loadExtraData(),
      ]);
      if (mounted) Toast.success('个人资料与会员信息已同步');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _handleClaimVip() async {
    final result = await widget.auth.vipClaim.claimNow(widget.auth.session);
    if (!mounted) return;
    if (result.status == VipClaimStatus.success ||
        result.status == VipClaimStatus.alreadyClaimed) {
      Toast.success(result.message.isNotEmpty ? result.message : '签到完成');
    } else if (result.message.isNotEmpty) {
      Toast.info(result.message);
    }
    await Future.wait([
      widget.auth.refreshProfile(silent: true),
      _loadExtraData(),
    ]);
  }

  Future<void> _handleAddAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LoginPage(
          auth: widget.auth,
          api: widget.api,
          isAddAccount: true,
        ),
      ),
    );
    if (mounted) {
      unawaited(_loadExtraData());
    }
  }

  Future<void> _handleSwitchAccount(SavedAccount account) async {
    if (_switchingUid != null || widget.auth.isLoading) return;
    setState(() => _switchingUid = account.userId);
    try {
      final ok = await widget.auth.switchAccount(account.userId);
      if (!mounted) return;
      if (ok) {
        Toast.success(
          '已切换到 ${widget.auth.profile?.nickname ?? account.displayName}',
        );
        unawaited(_loadExtraData());
      } else if ((widget.auth.errorMessage ?? '').isNotEmpty) {
        Toast.error(widget.auth.errorMessage!);
      }
    } finally {
      if (mounted) setState(() => _switchingUid = null);
    }
  }

  Future<void> _handleRemoveAccount(SavedAccount account) async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: '移除账号',
      message: '确定将「${account.displayName}」从本机移除吗？移除后需重新登录。',
      confirmText: '移除',
    );
    if (!confirmed || !mounted) return;
    await widget.auth.removeAccount(account.userId);
    if (!mounted) return;
    Toast.info('已从本机列表移除该账号');
    if (!widget.auth.isLoggedIn) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  Future<void> _handleLogout() async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: '退出登录',
      message: '确定要退出当前账号吗？',
      confirmText: '确认退出',
    );
    if (!confirmed || !mounted) return;
    await widget.auth.logout();
    if (!mounted) return;
    Toast.info('已退出登录');
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  static int? _calcDaysLeft(String? dateStr) {
    final trimmed = dateStr?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final normalized = trimmed.replaceAll('.', '-').replaceAll(' ', 'T');
    final parsed = DateTime.tryParse(normalized);
    if (parsed == null) return null;
    final diff = parsed.difference(DateTime.now());
    final days = (diff.inMilliseconds / 86400000).ceil();
    return days < 0 ? 0 : days;
  }

  static String _formatListenHours(Duration duration) {
    final mins = duration.inMinutes;
    if (mins <= 0) return '0 分钟';
    if (mins < 60) return '$mins 分钟';
    final hrs = (mins / 60).toStringAsFixed(1);
    return '$hrs 小时';
  }

  static String _formatDate(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d';
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.auth, widget.auth.vipClaim]),
      builder: (context, _) {
        final profile = widget.auth.profile;
        final session = widget.auth.session;
        final vipInfo = widget.auth.vipInfo;
        final currentUserId = session?.userId ?? '';
        final nickname =
            profile?.nickname ??
            session?.nickname ??
            (currentUserId.isNotEmpty ? '账号 $currentUserId' : '酷狗用户');
        final avatarUrl = profile?.avatarUrl ?? session?.avatarUrl;
        final hasVip = vipInfo?.hasVip ?? false;
        final vipBadge = _resolveVipBadge(vipInfo);
        final vipDesc = hasVip
            ? '已享有当前会员曲库与高品质听歌权益'
            : '当前未开通会员，可通过下方每日签到领取概念版 VIP';

        final now = DateTime.now();
        final todayStr = _formatDate(now);
        final monthPrefix = todayStr.substring(0, 7);
        final signMap = <String, VipReceiveItem>{};
        for (final item in _vipHistory?.items ?? const <VipReceiveItem>[]) {
          final day = item.day?.trim() ?? '';
          if (day.isNotEmpty) signMap[day] = item;
        }
        final todayItem = signMap[todayStr];
        final signedToday =
            todayItem != null ||
            widget.auth.vipClaim.lastStatus == VipClaimStatus.success ||
            widget.auth.vipClaim.lastStatus == VipClaimStatus.alreadyClaimed;
        final needsUpgrade =
            todayItem != null &&
            (todayItem.vipType?.toLowerCase() == 'tvip');
        final monthSignedDays = signMap.keys
            .where((d) => d.startsWith(monthPrefix))
            .length;
        final totalDaysInMonth = DateTime(now.year, now.month + 1, 0).day;

        final playlistCount = widget.auth.createdPlaylists.length;
        final favoriteCount = widget.auth.likedCount;
        final accounts = widget.auth.savedAccounts;

        return Scaffold(
          backgroundColor: palette.bgApp,
          appBar: AppBar(
            title: const Text('用户中心'),
            actions: [
              IconButton(
                tooltip: '同步资料',
                onPressed: _refreshing ? null : _handleRefresh,
                icon: _refreshing
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: palette.accent,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
              IconButton(
                tooltip: '添加账号',
                onPressed: _handleAddAccount,
                icon: const Icon(Icons.person_add_alt_1_outlined),
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _handleRefresh,
            color: palette.accent,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
              children: [
                // 1. 个人资料名片卡
                _SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(28),
                            child: SizedBox(
                              width: 56,
                              height: 56,
                              child: avatarUrl != null && avatarUrl.isNotEmpty
                                  ? Artwork(
                                      url: avatarUrl,
                                      size: 56,
                                      borderRadius: 28,
                                    )
                                  : Container(
                                      color: palette.accentSoft,
                                      alignment: Alignment.center,
                                      child: Text(
                                        nickname.isNotEmpty
                                            ? nickname[0].toUpperCase()
                                            : 'U',
                                        style: TextStyle(
                                          fontSize: 22,
                                          fontWeight: FontWeight.w800,
                                          color: palette.accent,
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      nickname,
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: hasVip
                                            ? palette.accentSoft
                                            : palette.bgInput,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        vipBadge,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: hasVip
                                              ? palette.accent
                                              : palette.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                if (currentUserId.isNotEmpty)
                                  GestureDetector(
                                    onTap: () {
                                      Clipboard.setData(
                                        ClipboardData(text: currentUserId),
                                      );
                                      Toast.success('已复制 ID: $currentUserId');
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.bgInput,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            'ID: $currentUserId',
                                            style: AppTextStyles.tabular(
                                              TextStyle(
                                                fontSize: 12,
                                                color: palette.textSecondary,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Icon(
                                            Icons.copy_rounded,
                                            size: 12,
                                            color: palette.textMuted,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Divider(height: 1, color: palette.borderHairline),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _StatColumn(
                            value: '$playlistCount',
                            label: '我的歌单',
                          ),
                          _StatColumn(
                            value: '$favoriteCount',
                            label: '我喜欢',
                          ),
                          _StatColumn(
                            value: '${_stats.totalPlays}',
                            label: '累计播放',
                          ),
                          _StatColumn(
                            value: _formatListenHours(_stats.totalListenTime),
                            label: '累计听歌',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // 2. 会员等级与权益卡
                _SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.workspace_premium_rounded,
                            size: 18,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '会员等级与权益',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          _StatusPill(
                            label: hasVip ? '生效中' : '未开通',
                            active: hasVip,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        vipBadge,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: palette.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        vipDesc,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: palette.textSecondary,
                        ),
                      ),
                      if (vipInfo != null && vipInfo.busiVip.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Divider(height: 1, color: palette.borderHairline),
                        const SizedBox(height: 8),
                        for (final item in vipInfo.busiVip)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.typeLabel ??
                                            (item.busiType?.toUpperCase() ??
                                                '酷狗 VIP'),
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        item.vipEndTime != null &&
                                                item.vipEndTime!.isNotEmpty
                                            ? '有效期至 ${item.vipEndTime}'
                                            : '暂无到期信息',
                                        style: AppTextStyles.tabular(
                                          TextStyle(
                                            fontSize: 11.5,
                                            color: palette.textMuted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Builder(
                                  builder: (_) {
                                    final days = _calcDaysLeft(item.vipEndTime);
                                    final label = item.active
                                        ? (days != null
                                              ? '剩 $days 天'
                                              : '生效中')
                                        : '未生效';
                                    return Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: item.active
                                            ? palette.accentSoft
                                            : palette.bgInput,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        label,
                                        style: AppTextStyles.tabular(
                                          TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: item.active
                                                ? palette.accent
                                                : palette.textMuted,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // 3. 每日签到与本月签到日历卡
                _SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.calendar_month_rounded,
                            size: 18,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '每日签到（${now.year}年${now.month}月）',
                              style: AppTextStyles.tabular(
                                TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          _StatusPill(
                            label: signedToday
                                ? (needsUpgrade ? '待升级概念版' : '今日已签到')
                                : '今日未签到',
                            active: signedToday && !needsUpgrade,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '本月已签到 $monthSignedDays 天',
                                  style: AppTextStyles.tabular(
                                    TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  widget.auth.vipClaim.lastMessage.isNotEmpty
                                      ? widget.auth.vipClaim.lastMessage
                                      : (signedToday
                                            ? '今日概念版 VIP 权益已到账'
                                            : '每日签到可领取酷狗概念版 1 天 VIP'),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton(
                            onPressed: widget.auth.vipClaim.isClaiming
                                ? null
                                : _handleClaimVip,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                            ),
                            child: Text(
                              widget.auth.vipClaim.isClaiming
                                  ? '签到中...'
                                  : needsUpgrade
                                  ? '升级概念版'
                                  : signedToday
                                  ? '核验签到'
                                  : '立即签到',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      // 本月签到日历网格（7 列）
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 7,
                              mainAxisSpacing: 6,
                              crossAxisSpacing: 6,
                              childAspectRatio: 1.25,
                            ),
                        itemCount: totalDaysInMonth,
                        itemBuilder: (context, index) {
                          final dayNum = index + 1;
                          final dateStr =
                              '$monthPrefix-${dayNum.toString().padLeft(2, '0')}';
                          final isToday = dayNum == now.day;
                          final signed =
                              signMap.containsKey(dateStr) ||
                              (isToday && signedToday);
                          return Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: signed
                                  ? palette.accent
                                  : palette.bgInput,
                              borderRadius: BorderRadius.circular(8),
                              border: isToday
                                  ? Border.all(
                                      color: signed
                                          ? palette.textPrimary
                                          : palette.accent,
                                      width: 1.4,
                                    )
                                  : null,
                            ),
                            child: Text(
                              '$dayNum',
                              style: AppTextStyles.tabular(
                                TextStyle(
                                  fontSize: 12,
                                  fontWeight: signed || isToday
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: signed
                                      ? Colors.white
                                      : (isToday
                                            ? palette.accent
                                            : palette.textSecondary),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 10),
                      Divider(height: 1, color: palette.borderHairline),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          '启动时自动签到领取概念版每日 VIP',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textPrimary,
                          ),
                        ),
                        value: widget.auth.vipClaim.autoEnabled,
                        onChanged: widget.auth.vipClaim.setAutoEnabled,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // 4. 多账号管理卡
                _SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.switch_account_outlined,
                            size: 18,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '已存账号与切换 (${accounts.length})',
                              style: AppTextStyles.tabular(
                                TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _handleAddAccount,
                            child: const Text('登录新账号'),
                          ),
                        ],
                      ),
                      if (accounts.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Text(
                            '暂无其它已保存账号，可点击右上角「登录新账号」添加',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.textMuted,
                            ),
                          ),
                        )
                      else
                        for (var i = 0; i < accounts.length; i++) ...[
                          if (i > 0)
                            Divider(height: 1, color: palette.borderHairline),
                          _AccountRow(
                            account: accounts[i],
                            isCurrent: accounts[i].userId == currentUserId,
                            switching: _switchingUid == accounts[i].userId,
                            onSwitch: () => _handleSwitchAccount(accounts[i]),
                            onRemove: () => _handleRemoveAccount(accounts[i]),
                          ),
                        ],
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // 退出登录按钮
                OutlinedButton.icon(
                  onPressed: widget.auth.isLoading ? null : _handleLogout,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                    side: BorderSide(
                      color: Theme.of(
                        context,
                      ).colorScheme.error.withValues(alpha: 0.4),
                    ),
                    minimumSize: const Size.fromHeight(44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                  ),
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text(
                    '退出当前账号',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _resolveVipBadge(UserVipInfo? vipInfo) {
    if (vipInfo == null || !vipInfo.hasVip) return '普通用户';
    if (vipInfo.isSuperVip == true) return '超级 VIP';
    if (vipInfo.isConceptVip == true) return '概念版 VIP';
    final label = vipInfo.activeVip?.typeLabel;
    if (label != null && label.isNotEmpty) return label;
    if ((vipInfo.vipType ?? 0) > 0) return 'VIP (Lv.${vipInfo.vipType})';
    return '酷狗 VIP';
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(
          color: palette.borderHairline,
          width: AppBorder.hairline,
        ),
      ),
      child: child,
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.tabular(
              TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: palette.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: TextStyle(fontSize: 11.5, color: palette.textMuted),
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: active ? palette.accentSoft : palette.bgInput,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: active ? palette.accent : palette.textSecondary,
        ),
      ),
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.account,
    required this.isCurrent,
    required this.switching,
    required this.onSwitch,
    required this.onRemove,
  });

  final SavedAccount account;
  final bool isCurrent;
  final bool switching;
  final VoidCallback onSwitch;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final palette = context.ncPalette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: SizedBox(
              width: 38,
              height: 38,
              child:
                  account.avatarUrl != null && account.avatarUrl!.isNotEmpty
                  ? Artwork(
                      url: account.avatarUrl,
                      size: 38,
                      borderRadius: 20,
                    )
                  : Container(
                      color: palette.accentSoft,
                      alignment: Alignment.center,
                      child: Text(
                        account.displayName.isNotEmpty
                            ? account.displayName[0].toUpperCase()
                            : 'U',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: palette.accent,
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        account.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '当前使用',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'ID: ${account.userId}',
                  style: AppTextStyles.tabular(
                    TextStyle(fontSize: 11.5, color: palette.textMuted),
                  ),
                ),
              ],
            ),
          ),
          if (!isCurrent)
            TextButton(
              onPressed: switching ? null : onSwitch,
              child: Text(switching ? '切换中...' : '切换'),
            ),
          IconButton(
            tooltip: '移除',
            onPressed: onRemove,
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: palette.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}
