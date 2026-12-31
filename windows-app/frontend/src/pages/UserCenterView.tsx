import { useEffect, useMemo, useState } from 'preact/hooks';
import { AppSettings, api, coverProxyUrl } from '../api/client';
import { Icon } from '../components/Icons';

interface BusiVipItem {
  isVip: boolean;
  productType: string;
  label: string;
  beginTime: string;
  endTime: string;
  daysLeft: number | null;
}

interface ParsedVipInfo {
  hasVip: boolean;
  badgeLabel: string;
  levelDesc: string;
  items: BusiVipItem[];
  primaryExpiry: string;
  primaryDaysLeft: number | null;
}

interface SignRecordItem {
  day: string;
  vipType: string;
  receiveVip: number;
}

function unwrapData(raw: any): any {
  if (!raw || typeof raw !== 'object') return {};
  if (raw.data && typeof raw.data === 'object' && !Array.isArray(raw.data)) {
    return { ...raw, ...raw.data };
  }
  return raw;
}

function calcDaysLeft(dateStr: string): number | null {
  const trimmed = String(dateStr || '').trim();
  if (!trimmed) return null;
  const normalized = trimmed.replace(/\./g, '-').replace(' ', 'T');
  const parsed = Date.parse(normalized);
  if (Number.isNaN(parsed)) return null;
  const diffMs = parsed - Date.now();
  return Math.max(0, Math.ceil(diffMs / 86400000));
}

function parseVipInfo(raw: any): ParsedVipInfo {
  const data = unwrapData(raw);
  const rawList: any[] = Array.isArray(data.busi_vip) ? data.busi_vip : [];
  const items: BusiVipItem[] = rawList
    .filter((v) => v && typeof v === 'object')
    .map((v) => {
      const productType = String(v.product_type || '').toLowerCase();
      const label = productType === 'svip'
        ? '概念版 VIP'
        : productType === 'tvip'
          ? '畅听 VIP'
          : (v.busi_type ? `${String(v.busi_type).toUpperCase()} VIP` : '酷狗 VIP');
      const endTime = String(v.vip_end_time || '').trim();
      return {
        isVip: Number(v.is_vip) === 1,
        productType,
        label,
        beginTime: String(v.vip_begin_time || '').trim(),
        endTime,
        daysLeft: calcDaysLeft(endTime),
      };
    });

  const activeItems = items.filter((it) => it.isVip);
  const isSuper = Boolean(data.isSuperVip) || Number(data.is_super_vip) === 1;
  const isConcept = Boolean(data.isConceptVip) || activeItems.some((it) => it.productType === 'svip');
  const isVipFlag = Number(data.is_vip) === 1;
  const vipTypeNum = Number(data.vip_type || 0);
  const hasVip = isVipFlag || isSuper || isConcept || activeItems.length > 0;

  let badgeLabel = '普通用户';
  let levelDesc = '当前未开通会员，可通过右侧每日签到领取概念版 VIP';
  if (isSuper) {
    badgeLabel = '超级 VIP';
    levelDesc = '已尊享全站无损音质与完整曲库权益';
  } else if (isConcept) {
    badgeLabel = '概念版 VIP';
    levelDesc = '已享有概念版 VIP 曲库与高品质听歌权益';
  } else if (activeItems.length > 0) {
    badgeLabel = activeItems[0].label;
    levelDesc = '已享有当前会员曲库与高品质听歌权益';
  } else if (hasVip) {
    badgeLabel = vipTypeNum > 0 ? `VIP (Lv.${vipTypeNum})` : '酷狗 VIP';
    levelDesc = '已享有会员曲库与高品质听歌权益';
  }

  const primary = activeItems.find((it) => it.productType === 'svip') || activeItems[0] || null;

  return {
    hasVip,
    badgeLabel,
    levelDesc,
    items: activeItems.length > 0 ? activeItems : items,
    primaryExpiry: primary?.endTime || '',
    primaryDaysLeft: primary?.daysLeft ?? null,
  };
}

function parseSignRecords(raw: any): SignRecordItem[] {
  const data = unwrapData(raw);
  const list = Array.isArray(data.list) ? data.list : [];
  const out: SignRecordItem[] = [];
  for (const item of list) {
    if (!item || typeof item !== 'object') continue;
    const day = String(item.day || '').trim();
    if (!day) continue;
    out.push({
      day,
      vipType: String(item.vip_type || '').toLowerCase(),
      receiveVip: Number(item.receive_vip || 0),
    });
  }
  return out;
}

function formatTodayStr(): string {
  const now = new Date();
  const y = now.getFullYear();
  const m = String(now.getMonth() + 1).padStart(2, '0');
  const d = String(now.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

function formatDurationHours(ms: number): string {
  if (!ms || ms <= 0) return '0 分钟';
  const mins = Math.floor(ms / 60000);
  if (mins < 60) return `${mins} 分钟`;
  const hrs = (mins / 60).toFixed(1);
  return `${hrs} 小时`;
}

export function UserCenterView({
  auth,
  userProfile,
  userVip,
  vipRecord,
  settings,
  playlistCount,
  favoriteCount,
  refreshing,
  claimingVip,
  onRefresh,
  onClaimVip,
  onToggleAutoClaim,
  onOpenLoginModal,
  onSwitchAccount,
  onRemoveAccount,
  onLogout,
  toast,
}: {
  auth: any;
  userProfile: any;
  userVip: any;
  vipRecord: any;
  settings: AppSettings | null;
  playlistCount: number;
  favoriteCount: number;
  refreshing: boolean;
  claimingVip: boolean;
  onRefresh: () => void;
  onClaimVip: () => void;
  onToggleAutoClaim: (enabled: boolean) => void;
  onOpenLoginModal: () => void;
  onSwitchAccount: (userid: string) => void;
  onRemoveAccount: (userid: string) => void;
  onLogout: () => void;
  toast: (msg: string) => void;
}) {
  const [avatarFailed, setAvatarFailed] = useState(false);
  const [confirmLogout, setConfirmLogout] = useState(false);
  const [switchingUid, setSwitchingUid] = useState('');
  const [stats, setStats] = useState<{ totalPlays: number; totalListenMs: number }>({
    totalPlays: 0,
    totalListenMs: 0,
  });

  const profile = useMemo(() => unwrapData(userProfile), [userProfile]);
  const currentUserId = String(auth?.session?.userid || profile.userid || '');
  const nickname = String(profile.nickname || auth?.session?.nickname || currentUserId || '酷狗用户');
  const avatarUrl = String(profile.pic || profile.avatar || '').trim();
  const signature = String(profile.descri || profile.signature || profile.intro || '').trim();
  const userLevel = Number(profile.p_grade || profile.grade || 0);
  const genderNum = Number(profile.gender ?? profile.sex ?? -1);
  const genderLabel = genderNum === 1 ? '男' : genderNum === 0 ? '女' : '';

  useEffect(() => {
    setAvatarFailed(false);
  }, [avatarUrl]);

  useEffect(() => {
    api('/api/history')
      .then((res) => {
        if (res?.stats) {
          setStats({
            totalPlays: Number(res.stats.totalPlays || 0),
            totalListenMs: Number(res.stats.totalListenMs || 0),
          });
        }
      })
      .catch(() => {});
  }, [currentUserId]);

  const vipInfo = useMemo(() => parseVipInfo(userVip), [userVip]);
  const signRecords = useMemo(() => parseSignRecords(vipRecord), [vipRecord]);

  const todayStr = formatTodayStr();
  const todayMonthPrefix = todayStr.slice(0, 7); // YYYY-MM

  const { signedToday, todayRecord, monthSignedDays, monthSignedMap } = useMemo(() => {
    const map = new Map<string, SignRecordItem>();
    let todayItem: SignRecordItem | null = null;
    for (const r of signRecords) {
      map.set(r.day, r);
      if (r.day === todayStr) todayItem = r;
    }
    const thisMonthCount = Array.from(map.keys()).filter((d) => d.startsWith(todayMonthPrefix)).length;
    const localRunKey = String(auth?.vipClaim?.lastRunKey || '');
    const localClaimedToday = localRunKey === `${currentUserId}@${todayStr}`
      && (auth?.vipClaim?.lastStatus === 'success' || auth?.vipClaim?.lastStatus === 'alreadyClaimed');

    return {
      signedToday: Boolean(todayItem) || localClaimedToday,
      todayRecord: todayItem,
      monthSignedDays: thisMonthCount,
      monthSignedMap: map,
    };
  }, [signRecords, todayStr, todayMonthPrefix, auth?.vipClaim, currentUserId]);

  const needsUpgrade = Boolean(todayRecord && todayRecord.vipType === 'tvip');

  const monthDays = useMemo(() => {
    const now = new Date();
    const year = now.getFullYear();
    const month = now.getMonth();
    const totalDays = new Date(year, month + 1, 0).getDate();
    const todayDay = now.getDate();
    const items: { dayNum: number; dateStr: string; signed: boolean; isToday: boolean; vipType: string }[] = [];
    for (let d = 1; d <= totalDays; d++) {
      const dateStr = `${year}-${String(month + 1).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
      const rec = monthSignedMap.get(dateStr);
      items.push({
        dayNum: d,
        dateStr,
        signed: Boolean(rec) || (d === todayDay && signedToday),
        isToday: d === todayDay,
        vipType: rec?.vipType || '',
      });
    }
    return items;
  }, [monthSignedMap, signedToday]);

  const accounts: any[] = Array.isArray(auth?.accounts) ? auth.accounts : [];

  const copyUserId = async () => {
    if (!currentUserId) return;
    try {
      await navigator.clipboard.writeText(currentUserId);
      toast(`已复制 ID: ${currentUserId}`);
    } catch {
      toast(`当前账号 ID: ${currentUserId}`);
    }
  };

  const handleSwitch = async (uid: string) => {
    if (switchingUid) return;
    setSwitchingUid(uid);
    try {
      await onSwitchAccount(uid);
    } finally {
      setSwitchingUid('');
    }
  };

  return (
    <div class="uc-page">
      <div class="page-header" style={{ marginBottom: 14 }}>
        <div class="page-title">用户中心</div>
        <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <button class="btn btn-sm" disabled={refreshing} onClick={onRefresh}>
            <Icon name="refresh" size={13} />
            {refreshing ? '同步中...' : '同步资料'}
          </button>
          <button class="btn btn-sm" onClick={onOpenLoginModal}>
            <Icon name="user-plus" size={13} />
            添加 / 切换账号
          </button>
        </div>
      </div>

      {/* 1. 个人资料名片卡 */}
      <section class="uc-card uc-hero">
        <div class="uc-hero-main">
          <div class="uc-avatar-wrap">
            {avatarUrl && !avatarFailed ? (
              <img
                class="uc-avatar"
                src={coverProxyUrl(avatarUrl)}
                alt={nickname}
                onError={() => setAvatarFailed(true)}
              />
            ) : (
              <div class="uc-avatar uc-avatar-fallback">{nickname.slice(0, 1).toUpperCase()}</div>
            )}
          </div>

          <div class="uc-hero-info">
            <div class="uc-name-row">
              <span class="uc-nickname">{nickname}</span>
              <span class={`uc-badge ${vipInfo.hasVip ? 'vip' : ''}`}>
                <Icon name="crown" size={12} />
                {vipInfo.badgeLabel}
              </span>
              {userLevel > 0 && <span class="uc-badge tabular">Lv.{userLevel}</span>}
              {genderLabel && <span class="uc-badge">{genderLabel}</span>}
            </div>

            <div class="uc-meta-row">
              <span class="uc-id-chip tabular" title="点击复制账号 ID" onClick={copyUserId}>
                ID: {currentUserId || '-'}
                <Icon name="copy" size={12} />
              </span>
              {signature && <span class="uc-signature" title={signature}>{signature}</span>}
            </div>

            <div class="uc-stats-bar tabular">
              <div class="uc-stat-item">
                <span class="uc-stat-val">{playlistCount}</span>
                <span class="uc-stat-label">我的歌单</span>
              </div>
              <span class="uc-stat-sep" />
              <div class="uc-stat-item">
                <span class="uc-stat-val">{favoriteCount}</span>
                <span class="uc-stat-label">我喜欢的音乐</span>
              </div>
              <span class="uc-stat-sep" />
              <div class="uc-stat-item">
                <span class="uc-stat-val">{stats.totalPlays}</span>
                <span class="uc-stat-label">累计播放</span>
              </div>
              <span class="uc-stat-sep" />
              <div class="uc-stat-item">
                <span class="uc-stat-val">{formatDurationHours(stats.totalListenMs)}</span>
                <span class="uc-stat-label">累计听歌</span>
              </div>
            </div>
          </div>
        </div>

        <div class="uc-hero-actions">
          {!confirmLogout ? (
            <button class="btn btn-sm uc-btn-danger" onClick={() => setConfirmLogout(true)}>
              <Icon name="logout" size={13} />
              退出登录
            </button>
          ) : (
            <div class="uc-logout-confirm">
              <span>确认退出当前账号？</span>
              <button
                class="btn btn-sm btn-primary"
                onClick={() => {
                  setConfirmLogout(false);
                  onLogout();
                }}
              >
                确认退出
              </button>
              <button class="btn btn-sm" onClick={() => setConfirmLogout(false)}>取消</button>
            </div>
          )}
        </div>
      </section>

      {/* 2. 会员等级 & 每日签到双栏卡 */}
      <div class="uc-grid">
        {/* 左卡：会员等级与权益 */}
        <section class="uc-card">
          <div class="uc-card-head">
            <div class="uc-card-title">
              <Icon name="crown" size={15} />
              <span>会员等级与权益</span>
            </div>
            <span class={`uc-status-pill ${vipInfo.hasVip ? 'ok' : 'idle'}`}>
              <span class="uc-dot" />
              {vipInfo.hasVip ? '生效中' : '未开通'}
            </span>
          </div>

          <div class="uc-vip-summary">
            <div class="uc-vip-level">{vipInfo.badgeLabel}</div>
            <div class="uc-vip-desc">{vipInfo.levelDesc}</div>
            {vipInfo.primaryExpiry && (
              <div class="uc-vip-expiry tabular">
                有效期至 {vipInfo.primaryExpiry}
                {vipInfo.primaryDaysLeft !== null && (
                  <span class="uc-days-left">剩余 {vipInfo.primaryDaysLeft} 天</span>
                )}
              </div>
            )}
          </div>

          {vipInfo.items.length > 0 && (
            <div class="uc-vip-list">
              {vipInfo.items.map((it, idx) => (
                <div key={`${it.productType}_${idx}`} class="uc-vip-row">
                  <div>
                    <div class="uc-vip-row-name">{it.label}</div>
                    <div class="uc-vip-row-time tabular">
                      {it.beginTime ? `${it.beginTime} 至 ` : '到期：'}
                      {it.endTime || '暂无到期信息'}
                    </div>
                  </div>
                  <span class={`uc-mini-tag tabular ${it.isVip ? 'active' : ''}`}>
                    {it.isVip ? (it.daysLeft !== null ? `剩 ${it.daysLeft} 天` : '生效中') : '未生效'}
                  </span>
                </div>
              ))}
            </div>
          )}
        </section>

        {/* 右卡：每日签到与 VIP 领取 */}
        <section class="uc-card">
          <div class="uc-card-head">
            <div class="uc-card-title">
              <Icon name="calendar" size={15} />
              <span>每日签到</span>
            </div>
            <span class={`uc-status-pill ${signedToday ? (needsUpgrade ? 'warn' : 'ok') : 'pending'}`}>
              <span class="uc-dot" />
              {signedToday ? (needsUpgrade ? '待升级概念版' : '今日已签到') : '今日未签到'}
            </span>
          </div>

          <div class="uc-sign-action-row">
            <div>
              <div class="uc-sign-headline tabular">
                本月已签到 <strong>{monthSignedDays}</strong> 天
              </div>
              <div class="uc-sign-sub">
                {auth?.vipClaim?.lastMessage
                  ? auth.vipClaim.lastMessage
                  : (signedToday ? '今日概念版 VIP 权益已到账' : '每日签到可领取酷狗概念版 1 天 VIP')}
              </div>
            </div>
            <button
              class={`btn btn-sm ${signedToday && !needsUpgrade ? '' : 'btn-primary'}`}
              disabled={claimingVip}
              onClick={onClaimVip}
            >
              <Icon name="check-circle" size={14} />
              {claimingVip
                ? '签到中...'
                : needsUpgrade
                  ? '升级概念版 VIP'
                  : signedToday
                    ? '已签到 · 核验'
                    : '立即签到'}
            </button>
          </div>

          <div class="uc-calendar">
            {monthDays.map((d) => (
              <div
                key={d.dateStr}
                class={`uc-cal-day tabular ${d.signed ? 'signed' : ''} ${d.isToday ? 'today' : ''}`}
                title={`${d.dateStr}${d.signed ? (d.vipType === 'tvip' ? ' · 畅听VIP' : ' · 已签到') : ' · 未签到'}`}
              >
                {d.dayNum}
              </div>
            ))}
          </div>

          {settings && (
            <label class="uc-auto-toggle">
              <input
                type="checkbox"
                checked={settings.autoClaimVip}
                onChange={(e) => onToggleAutoClaim(e.currentTarget.checked)}
              />
              <span>软件启动时自动签到领取概念版每日 VIP</span>
            </label>
          )}
        </section>
      </div>

      {/* 3. 多账号管理卡 */}
      <section class="uc-card">
        <div class="uc-card-head" style={{ marginBottom: 10 }}>
          <div class="uc-card-title">
            <Icon name="switch" size={15} />
            <span>已存账号与切换</span>
            <span class="uc-count-chip tabular">{accounts.length}</span>
          </div>
          <button class="btn btn-sm" onClick={onOpenLoginModal}>
            <Icon name="user-plus" size={13} />
            登录新账号
          </button>
        </div>

        {accounts.length === 0 ? (
          <div class="uc-empty">暂无其它已保存账号，可点击右上角「登录新账号」添加</div>
        ) : (
          <div class="uc-accounts-list">
            {accounts.map((acc: any) => {
              const uid = String(acc.userid || '');
              const isCurrent = uid === currentUserId;
              const accName = String(acc.nickname || uid || '酷狗用户');
              const accPic = String(acc.avatar || '').trim();
              return (
                <div key={uid} class={`uc-account-row ${isCurrent ? 'current' : ''}`}>
                  <div class="uc-account-left">
                    {accPic ? (
                      <img class="uc-acc-avatar" src={coverProxyUrl(accPic)} alt="" />
                    ) : (
                      <span class="uc-acc-avatar uc-avatar-fallback">{accName.slice(0, 1).toUpperCase()}</span>
                    )}
                    <div class="uc-acc-meta">
                      <div class="uc-acc-name">
                        <span>{accName}</span>
                        {isCurrent && <span class="uc-mini-tag active">当前使用</span>}
                        {acc.is_vip && <span class="uc-mini-tag">VIP</span>}
                      </div>
                      <div class="uc-acc-id tabular">ID: {uid}</div>
                    </div>
                  </div>
                  <div class="uc-account-ops">
                    {!isCurrent && (
                      <button
                        class="btn btn-sm btn-primary"
                        disabled={switchingUid === uid}
                        onClick={() => handleSwitch(uid)}
                      >
                        {switchingUid === uid ? '切换中...' : '切换账号'}
                      </button>
                    )}
                    <button
                      class="btn btn-sm"
                      title="仅从本机快捷列表移除"
                      onClick={() => onRemoveAccount(uid)}
                    >
                      移除
                    </button>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </section>
    </div>
  );
}
