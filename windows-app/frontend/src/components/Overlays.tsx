import { useEffect, useRef, useState } from 'preact/hooks';
import { EffectsConfig, LyricLine, PlayerState, api, coverProxyUrl, formatTime, progressStore } from '../api/client';
import { Icon } from './Icons';

function useEscClose(onClose: () => void) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onClose]);
}

export function ImmersivePlayer({
  state,
  lyrics,
  lyricsLoading,
  tab,
  lyricOffsetMs,
  onChangeOffset,
  onSeek,
  onClose,
}: {
  state: PlayerState;
  lyrics: LyricLine[];
  /** 换曲后新词尚未到达：显示「正在加载歌词」而非「暂无歌词」。 */
  lyricsLoading: boolean;
  tab: 'lyrics' | 'comments';
  lyricOffsetMs: number;
  onChangeOffset: (delta: number) => void;
  onSeek: (ms: number) => void;
  onClose: () => void;
}) {
  const [showTrans, setShowTrans] = useState(true);
  const [vinylMode, setVinylMode] = useState(true);
  const [coverFailed, setCoverFailed] = useState(false);
  const [comments, setComments] = useState<any[]>([]);
  const [loadingCmt, setLoadingCmt] = useState(false);
  const [posMs, setPosMs] = useState(() => progressStore.get().positionMs || state.positionMs);
  const scrollRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      if (document.fullscreenElement || document.querySelector('.modal-backdrop')) return;
      onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onClose]);

  useEffect(() => {
    setCoverFailed(false);
  }, [state.currentTrack?.hash, state.currentTrack?.id, state.currentTrack?.coverUrl, state.currentTrack?.localPath]);

  useEffect(() => {
    setPosMs(progressStore.get().positionMs || state.positionMs);
    return progressStore.subscribe(() => {
      setPosMs(progressStore.get().positionMs);
    });
  }, [state.currentTrack?.hash, state.currentTrack?.id]);

  const track = state.currentTrack;
  const adjPos = posMs + lyricOffsetMs;
  let activeIdx = -1;
  for (let i = 0; i < lyrics.length; i++) {
    if (adjPos >= lyrics[i].timeMs) activeIdx = i;
    else break;
  }

  useEffect(() => {
    if (tab !== 'lyrics' || activeIdx < 0 || !scrollRef.current) return;
    const container = scrollRef.current;
    const el = container.children[activeIdx] as HTMLElement | undefined;
    if (el) {
      const targetTop = el.offsetTop - (container.clientHeight - el.clientHeight) / 2;
      container.scrollTo({ top: Math.max(0, targetTop), behavior: 'smooth' });
    }
  }, [activeIdx, tab]);

  useEffect(() => {
    if (tab !== 'comments') return;
    if (!track?.albumAudioId) {
      setComments([]);
      setLoadingCmt(false);
      return;
    }
    let cancelled = false;
    setLoadingCmt(true);
    api(`/api/kg/comment/music?mixsongid=${encodeURIComponent(track.albumAudioId)}&page=1&pagesize=30`)
      .then((res) => { if (!cancelled) setComments(res?.list || res?.data?.list || []); })
      .catch(() => { if (!cancelled) setComments([]); })
      .finally(() => { if (!cancelled) setLoadingCmt(false); });
    return () => { cancelled = true; };
  }, [tab, track?.albumAudioId]);

  if (!track) return null;
  const hasCover = Boolean(track.coverUrl || track.localPath) && !coverFailed;
  const coverSrc = hasCover ? coverProxyUrl(track.coverUrl, track.localPath) : '';

  return (
    <div class="immersive-overlay">
      {coverSrc && <div class="immersive-bg" style={{ backgroundImage: `url("${coverSrc}")` }} />}
      <div class="immersive-veil" aria-hidden="true" />

      <div class="immersive-body">
        <div class="vinyl-stage">
          {vinylMode ? (
            <div class={`vinyl-disc ${state.playing ? 'spinning' : ''}`}>
              {coverSrc ? (
                <img src={coverSrc} alt="" onError={() => setCoverFailed(true)} />
              ) : (
                <div class="vinyl-cover-fallback">
                  <Icon name="music" size={48} />
                </div>
              )}
            </div>
          ) : coverSrc ? (
            <img src={coverSrc} alt="" onError={() => setCoverFailed(true)} style={{ width: 280, height: 280, borderRadius: 16, objectFit: 'cover', boxShadow: 'var(--shadow-lg)' }} />
          ) : (
            <div class="vinyl-cover-fallback square">
              <Icon name="music" size={64} />
            </div>
          )}
          <div style={{ textAlign: 'center', maxWidth: 360 }}>
            <div style={{ fontSize: 20, fontWeight: 700 }}>{track.title}</div>
            <div style={{ fontSize: 13.5, color: 'var(--text-secondary)', marginTop: 6 }}>
              {track.artist}{track.albumName ? ` · ${track.albumName}` : ''}
            </div>
            <div class="immersive-stage-actions">
              <button class="immersive-ghost-btn" onClick={() => setVinylMode(!vinylMode)}>
                {vinylMode ? '切换方封' : '切换黑胶'}
              </button>
            </div>
          </div>
        </div>

        {tab === 'lyrics' ? (
          <div class="immersive-right-pane">
            <div class="immersive-lyric-tools">
              <button class={`immersive-ghost-btn ${showTrans ? 'active' : ''}`} onClick={() => setShowTrans(!showTrans)}>
                {showTrans ? '译文已开' : '显示译文'}
              </button>
              <button class="immersive-ghost-btn tabular" onClick={() => onChangeOffset(-500)} title="歌词提前 0.5 秒">-0.5s</button>
              {lyricOffsetMs !== 0 && (
                <span class="immersive-offset-pill tabular">{lyricOffsetMs > 0 ? `+${(lyricOffsetMs / 1000).toFixed(1)}s` : `${(lyricOffsetMs / 1000).toFixed(1)}s`}</span>
              )}
              <button class="immersive-ghost-btn tabular" onClick={() => onChangeOffset(500)} title="歌词延后 0.5 秒">+0.5s</button>
            </div>
            <div class="lyric-scroll" ref={scrollRef}>
              {lyrics.length === 0 ? (
                <div style={{ color: 'var(--text-muted)', marginTop: 60 }}>{lyricsLoading ? '正在加载歌词...' : '纯音乐或暂无歌词'}</div>
              ) : (
                lyrics.map((ln, idx) => (
                  <div
                    key={`${ln.timeMs}_${idx}`}
                    class={`lyric-line ${idx === activeIdx ? 'active' : ''}`}
                    onClick={() => onSeek(ln.timeMs)}
                  >
                    <div>{ln.text}</div>
                    {showTrans && ln.translation && <div class="lyric-sub">{ln.translation}</div>}
                    {showTrans && !ln.translation && ln.romanization && <div class="lyric-sub">{ln.romanization}</div>}
                  </div>
                ))
              )}
            </div>
          </div>
        ) : (
          <div class="immersive-comments-scroll">
            {loadingCmt && <div style={{ color: 'var(--text-muted)' }}>加载热评中...</div>}
            {!loadingCmt && comments.length === 0 && <div style={{ color: 'var(--text-muted)' }}>暂无评论</div>}
            {comments.map((c: any, idx: number) => (
              <div key={idx} style={{ padding: '12px 0', borderBottom: '1px solid var(--immersive-divider)' }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, color: 'var(--text-muted)', marginBottom: 4 }}>
                  <span style={{ fontWeight: 600, color: 'var(--text-primary)' }}>{c.user_name || '听友'}</span>
                  <span class="tabular">赞 {c.like?.count || c.like_count || 0}</span>
                </div>
                <div style={{ fontSize: 13.5, lineHeight: 1.55 }}>{c.content}</div>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

export function QueueDrawer({
  state,
  fmActive = false,
  fmModeLabel = '默认漫游',
  onPlayIndex,
  onRemove,
  onClear,
  onClose,
}: {
  state: PlayerState;
  fmActive?: boolean;
  fmModeLabel?: string;
  onPlayIndex: (idx: number) => void;
  onRemove: (idx: number) => void;
  onClear: () => void;
  onClose: () => void;
}) {
  useEscClose(onClose);
  const cur = state.currentTrack;

  if (fmActive) {
    return (
      <div class="drawer">
        <div style={{ padding: '14px 16px', borderBottom: '1px solid var(--border)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div>
            <div style={{ fontWeight: 700, fontSize: 15 }}>私人漫游 FM</div>
            <div style={{ fontSize: 12, color: 'var(--accent)', fontWeight: 500 }}>
              盲盒漫游中 · {fmModeLabel}
            </div>
          </div>
          <div style={{ display: 'flex', gap: 6 }}>
            <button class="btn btn-sm" onClick={onClear}>退出漫游</button>
            <button class="btn btn-sm" onClick={onClose}>关闭</button>
          </div>
        </div>
        <div style={{ flex: 1, overflowY: 'auto', padding: '8px' }}>
          {cur && (
            <div class="side-item active" style={{ cursor: 'default' }}>
              <span style={{ flex: 1, overflow: 'hidden', textOverflow: 'ellipsis' }}>
                {cur.title} <span style={{ opacity: 0.72, fontSize: 12 }}>- {cur.artist}</span>
              </span>
              <span class="tabular" style={{ fontSize: 11.5, opacity: 0.75 }}>{formatTime(cur.durationMs)}</span>
            </div>
          )}
          <div class="fm-blind-queue-note">
            <Icon name="radio" size={18} />
            <div class="fm-blind-queue-title">盲盒电台不展示待播列表</div>
            <div class="fm-blind-queue-sub">
              后续曲目随播智能推荐，可通过底部播放栏切歌，或前往「私人 FM」查看刚听过的记录。
            </div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div class="drawer">
      <div style={{ padding: '14px 16px', borderBottom: '1px solid var(--border)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
        <div>
          <div style={{ fontWeight: 700, fontSize: 15 }}>播放队列</div>
          <div class="tabular" style={{ fontSize: 12, color: 'var(--text-muted)' }}>共 {state.queue.length} 首</div>
        </div>
        <div style={{ display: 'flex', gap: 6 }}>
          <button class="btn btn-sm" onClick={onClear}>清空</button>
          <button class="btn btn-sm" onClick={onClose}>关闭</button>
        </div>
      </div>
      <div style={{ flex: 1, overflowY: 'auto', padding: '6px 8px' }}>
        {state.queue.map((t, idx) => (
          <div
            key={`${t.hash}_${idx}`}
            class={`side-item ${idx === state.currentIndex ? 'active' : ''}`}
            onClick={() => onPlayIndex(idx)}
          >
            <span style={{ flex: 1, overflow: 'hidden', textOverflow: 'ellipsis' }}>
              {t.title} <span style={{ opacity: 0.72, fontSize: 12 }}>- {t.artist}</span>
            </span>
            <span class="tabular" style={{ fontSize: 11.5, opacity: 0.75 }}>{formatTime(t.durationMs)}</span>
            <button
              class="icon-btn"
              style={{ width: 24, height: 24, color: 'inherit' }}
              onClick={(e) => { e.stopPropagation(); onRemove(idx); }}
            >
              <Icon name="trash" size={13} />
            </button>
          </div>
        ))}
      </div>
    </div>
  );
}

export function EffectsModal({
  effects,
  presets,
  profiles,
  bandsHz,
  onSave,
  onClose,
}: {
  effects: EffectsConfig;
  presets: { name: string; levels: number[] }[];
  profiles: { name: string; description: string; eqLevels: number[]; bassBoost: boolean; bassStrength: number; surround: boolean; surroundStrength: number }[];
  bandsHz: number[];
  onSave: (next: EffectsConfig) => void;
  onClose: () => void;
}) {
  const [cfg, setCfg] = useState<EffectsConfig>({ ...effects, eqLevels: [...(effects.eqLevels || Array(10).fill(0))] });
  const latestVolumeRef = useRef({ volume: effects.volume, muted: effects.muted });
  const throttleRef = useRef<any>(null);

  useEscClose(onClose);

  useEffect(() => {
    latestVolumeRef.current = { volume: effects.volume, muted: effects.muted };
    setCfg((prev) => ({ ...prev, volume: effects.volume, muted: effects.muted }));
  }, [effects.volume, effects.muted]);

  useEffect(() => () => {
    if (throttleRef.current) clearTimeout(throttleRef.current);
  }, []);

  const update = (patch: Partial<EffectsConfig>, throttle = false) => {
    const next = { ...cfg, ...latestVolumeRef.current, ...patch };
    setCfg(next);
    if (throttle) {
      if (throttleRef.current) clearTimeout(throttleRef.current);
      throttleRef.current = setTimeout(() => {
        throttleRef.current = null;
        onSave(next);
      }, 90);
    } else {
      if (throttleRef.current) {
        clearTimeout(throttleRef.current);
        throttleRef.current = null;
      }
      onSave(next);
    }
  };

  return (
    <div class="modal-backdrop" onClick={onClose}>
      <div class="modal" style={{ width: 640 }} onClick={(e) => e.stopPropagation()}>
        <div class="page-header" style={{ marginBottom: 10 }}>
          <div style={{ fontSize: 17, fontWeight: 700 }}>专业音效与均衡器（纯 Go 实时 DSP）</div>
          <button class="btn btn-sm" onClick={onClose}>完成</button>
        </div>

        <div style={{ fontSize: 12.5, fontWeight: 600, color: 'var(--text-secondary)', marginBottom: 8 }}>精选音效档案</div>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(3, 1fr)', gap: 8, marginBottom: 14 }}>
          {profiles.map((p) => (
            <button
              key={p.name}
              class={`btn ${cfg.profileName === p.name ? 'btn-primary' : ''}`}
              style={{ flexDirection: 'column', alignItems: 'flex-start', borderRadius: 10, padding: '8px 10px' }}
              onClick={() => update({
                profileName: p.name,
                eqEnabled: true,
                eqPreset: '自定义',
                eqLevels: [...p.eqLevels],
                bassBoost: p.bassBoost,
                bassStrength: p.bassStrength,
                surround: p.surround,
                surroundStrength: p.surroundStrength,
              })}
            >
              <span style={{ fontWeight: 600 }}>{p.name}</span>
              <span style={{ fontSize: 11, opacity: 0.78 }}>{p.description}</span>
            </button>
          ))}
        </div>

        <div class="field-row">
          <span>10 段图形均衡器</span>
          <label><input type="checkbox" checked={cfg.eqEnabled} onChange={(e) => update({ eqEnabled: e.currentTarget.checked })} /> 启用</label>
        </div>
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 8 }}>
          {presets.map((pr) => (
            <button
              key={pr.name}
              class={`btn btn-sm ${cfg.eqPreset === pr.name ? 'btn-primary' : ''}`}
              onClick={() => update({ eqEnabled: true, eqPreset: pr.name, profileName: '', eqLevels: [...pr.levels] })}
            >
              {pr.name}
            </button>
          ))}
        </div>
        <div class="eq-grid">
          {bandsHz.map((hz, i) => (
            <div class="eq-band" key={hz}>
              <span class="tabular">{((cfg.eqLevels[i] || 0) / 100).toFixed(0)}dB</span>
              <input
                type="range"
                min={-1200}
                max={1200}
                step={50}
                value={cfg.eqLevels[i] || 0}
                onInput={(e) => {
                  const arr = [...cfg.eqLevels];
                  arr[i] = Number(e.currentTarget.value);
                  update({ eqEnabled: true, eqPreset: '自定义', eqLevels: arr }, true);
                }}
              />
              <span class="tabular">{hz >= 1000 ? `${hz / 1000}k` : hz}</span>
            </div>
          ))}
        </div>

        <div class="field-row">
          <span>低音增强（{Math.round(cfg.bassStrength * 100)}%）</span>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <input type="checkbox" checked={cfg.bassBoost} onChange={(e) => update({ bassBoost: e.currentTarget.checked })} />
            <input class="slider" style={{ width: 150 }} type="range" min={0} max={100} value={Math.round(cfg.bassStrength * 100)} onInput={(e) => update({ bassBoost: true, bassStrength: Number(e.currentTarget.value) / 100 }, true)} />
          </div>
        </div>
        <div class="field-row">
          <span>3D 空间虚拟环绕（{Math.round(cfg.surroundStrength * 100)}%）</span>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <input type="checkbox" checked={cfg.surround} onChange={(e) => update({ surround: e.currentTarget.checked })} />
            <input class="slider" style={{ width: 150 }} type="range" min={0} max={100} value={Math.round(cfg.surroundStrength * 100)} onInput={(e) => update({ surround: true, surroundStrength: Number(e.currentTarget.value) / 100 }, true)} />
          </div>
        </div>
        <div class="field-row">
          <span>EBU R128 智能响度均衡（防破音）</span>
          <input type="checkbox" checked={cfg.loudnessEnabled} onChange={(e) => update({ loudnessEnabled: e.currentTarget.checked })} />
        </div>
        <div class="field-row" style={{ borderBottom: 'none' }}>
          <span>无级变速播放（{cfg.speed.toFixed(2)}x）</span>
          <div style={{ display: 'flex', gap: 6 }}>
            {[0.75, 1.0, 1.25, 1.5, 2.0].map((sp) => (
              <button key={sp} class={`btn btn-sm ${Math.abs(cfg.speed - sp) < 0.02 ? 'btn-primary' : ''}`} onClick={() => update({ speed: sp })}>{sp}x</button>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}

export function LoginModal({
  accounts,
  currentUserId,
  onSuccess,
  onClose,
  toast,
}: {
  accounts: any[];
  currentUserId?: string;
  onSuccess: () => void;
  onClose: () => void;
  toast: (msg: string) => void;
}) {
  const [mode, setMode] = useState<'wx' | 'kg' | 'sms' | 'accounts'>('wx');
  const [qrImg, setQrImg] = useState('');
  const [qrText, setQrText] = useState('');
  const [statusMsg, setStatusMsg] = useState('');
  const [mobile, setMobile] = useState('');
  const [code, setCode] = useState('');

  useEscClose(onClose);

  useEffect(() => {
    let timer: any;
    let cancelled = false;
    if (mode === 'wx') {
      setStatusMsg('正在生成微信登录二维码...');
      setQrImg('');
      api('/api/kg/login/wx/create').then((res) => {
        if (cancelled) return;
        if (res?.qrcode_img) {
          setQrImg(res.qrcode_img);
          setStatusMsg('请使用微信扫码登录酷狗账号');
          const uuid = res.uuid;
          const poll = async () => {
            if (cancelled) return;
            try {
              const chk = await api(`/api/kg/login/wx/check?uuid=${encodeURIComponent(uuid)}`);
              if (cancelled) return;
              if (chk?.wx_errcode === 404) setStatusMsg('已扫码，请在手机上确认...');
              if (chk?.wx_errcode === 405 && chk?.wx_code) {
                setStatusMsg('正在换取酷狗登录凭证...');
                await api('/api/kg/login/openplat', { method: 'POST', body: JSON.stringify({ code: chk.wx_code }) });
                if (cancelled) return;
                toast('微信登录成功');
                onSuccess();
                return;
              }
            } catch { /* retry */ }
            if (!cancelled) timer = setTimeout(poll, 2200);
          };
          timer = setTimeout(poll, 2200);
        } else {
          setStatusMsg(res?.msg || '二维码生成失败');
        }
      }).catch((e) => { if (!cancelled) setStatusMsg(e.message); });
    } else if (mode === 'kg') {
      setStatusMsg('正在获取酷狗扫码密钥...');
      setQrImg('');
      api('/api/kg/login/qr/key').then((res) => {
        if (cancelled) return;
        const key = res?.qrcode || res?.data?.qrcode || '';
        const img = res?.qrcode_img || '';
        if (img) setQrImg(img);
        if (key) {
          setQrText(`https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=3116&qrcode=${key}`);
          setStatusMsg('请使用酷狗音乐 App 扫码确认');
          const poll = async () => {
            if (cancelled) return;
            try {
              const chk = await api(`/api/kg/login/qr/check?key=${encodeURIComponent(key)}`);
              if (cancelled) return;
              if (chk?.status === 4 && chk?.token) {
                toast('酷狗扫码登录成功');
                onSuccess();
                return;
              }
            } catch { /* retry */ }
            if (!cancelled) timer = setTimeout(poll, 2200);
          };
          timer = setTimeout(poll, 2200);
        }
      }).catch((e) => { if (!cancelled) setStatusMsg(e.message); });
    }
    return () => { cancelled = true; if (timer) clearTimeout(timer); };
  }, [mode]);

  const sendSms = async () => {
    if (!mobile) return;
    try {
      await api('/api/kg/captcha/sent', { method: 'POST', body: JSON.stringify({ mobile }) });
      toast('验证码已发送');
    } catch (e: any) { toast(e.message); }
  };

  const loginSms = async () => {
    if (!mobile || !code) return;
    try {
      await api('/api/kg/login/cellphone', { method: 'POST', body: JSON.stringify({ mobile, code }) });
      toast('手机号登录成功');
      onSuccess();
    } catch (e: any) { toast(e.message); }
  };

  return (
    <div class="modal-backdrop" onClick={onClose}>
      <div class="modal" style={{ width: 460 }} onClick={(e) => e.stopPropagation()}>
        <div class="page-header" style={{ marginBottom: 12 }}>
          <div style={{ fontSize: 17, fontWeight: 700 }}>账号登录与多账号切换</div>
          <button class="btn btn-sm" onClick={onClose}>关闭</button>
        </div>
        <div class="tabs" style={{ marginBottom: 14 }}>
          <button class={`tab-btn ${mode === 'wx' ? 'active' : ''}`} onClick={() => setMode('wx')}>微信扫码</button>
          <button class={`tab-btn ${mode === 'kg' ? 'active' : ''}`} onClick={() => setMode('kg')}>酷狗扫码</button>
          <button class={`tab-btn ${mode === 'sms' ? 'active' : ''}`} onClick={() => setMode('sms')}>短信登录</button>
          <button class={`tab-btn ${mode === 'accounts' ? 'active' : ''}`} onClick={() => setMode('accounts')}>已存账号 ({accounts.length})</button>
        </div>

        {(mode === 'wx' || mode === 'kg') && (
          <div style={{ textAlign: 'center', padding: '14px 0' }}>
            {qrImg ? (
              <img src={qrImg} style={{ width: 196, height: 196, borderRadius: 12, border: '1px solid var(--border)' }} />
            ) : qrText ? (
              <div style={{ padding: 14, background: 'var(--bg-app)', borderRadius: 10, fontSize: 12, wordBreak: 'break-all', userSelect: 'text' }}>{qrText}</div>
            ) : null}
            <div style={{ marginTop: 12, color: 'var(--text-secondary)', fontSize: 13 }}>{statusMsg}</div>
          </div>
        )}

        {mode === 'sms' && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            <input class="input" placeholder="输入手机号" value={mobile} onInput={(e) => setMobile(e.currentTarget.value)} />
            <div style={{ display: 'flex', gap: 8 }}>
              <input class="input" style={{ flex: 1 }} placeholder="输入短信验证码" value={code} onInput={(e) => setCode(e.currentTarget.value)} />
              <button class="btn" onClick={sendSms}>发送验证码</button>
            </div>
            <button class="btn btn-primary" style={{ justifyContent: 'center', marginTop: 6 }} onClick={loginSms}>登录</button>
          </div>
        )}

        {mode === 'accounts' && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
            {accounts.length === 0 && <div style={{ color: 'var(--text-muted)', padding: 16, textAlign: 'center' }}>暂无已保存的切换账号</div>}
            {accounts.map((acc) => (
              <div key={acc.userid} class="field-row">
                <div>
                  <div style={{ fontWeight: 600 }}>{acc.nickname || acc.userid} {acc.userid === currentUserId ? '(当前)' : ''}</div>
                  <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>ID: {acc.userid}</div>
                </div>
                <div style={{ display: 'flex', gap: 6 }}>
                  <button class="btn btn-sm btn-primary" onClick={async () => {
                    try {
                      await api('/api/auth/accounts/switch', { method: 'POST', body: JSON.stringify({ userid: acc.userid }) });
                      toast('已切换账号');
                      onSuccess();
                    } catch (e: any) { toast(e.message); }
                  }}>切换</button>
                  <button class="btn btn-sm" onClick={async () => {
                    try {
                      await api('/api/auth/accounts/remove', { method: 'POST', body: JSON.stringify({ userid: acc.userid }) });
                      onSuccess();
                    } catch (e: any) { toast(e.message); }
                  }}>移除</button>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

export function ImportPlaylistModal({ onClose, onImported, toast }: { onClose: () => void; onImported: (name: string, songs: string[]) => void; toast: (m: string) => void }) {
  const [text, setText] = useState('');
  const [loading, setLoading] = useState(false);

  useEscClose(onClose);

  const parse = async () => {
    if (!text.trim()) return;
    setLoading(true);
    try {
      const res = await api('/api/kg/playlist/external/parse', { method: 'POST', body: JSON.stringify({ sourceText: text }) });
      if (!res?.success) {
        toast(res?.errorMessage || '解析失败');
      } else {
        toast(`解析成功：${res.sourcePlatform}「${res.playlistName}」(${res.songNames?.length || 0}首)`);
        onImported(res.playlistName, res.songNames || []);
      }
    } catch (e: any) { toast(e.message); }
    finally { setLoading(false); }
  };

  return (
    <div class="modal-backdrop" onClick={onClose}>
      <div class="modal" style={{ width: 480 }} onClick={(e) => e.stopPropagation()}>
        <div class="page-header" style={{ marginBottom: 10 }}>
          <div style={{ fontSize: 16, fontWeight: 700 }}>导入网易云 / QQ 音乐歌单</div>
          <button class="btn btn-sm" onClick={onClose}>关闭</button>
        </div>
        <textarea
          class="input"
          rows={4}
          style={{ width: '100%', resize: 'vertical' }}
          placeholder="粘贴网易云音乐或 QQ 音乐分享歌单链接..."
          value={text}
          onInput={(e) => setText(e.currentTarget.value)}
        />
        <div style={{ display: 'flex', justifyContent: 'flex-end', marginTop: 12 }}>
          <button class="btn btn-primary" disabled={loading} onClick={parse}>{loading ? '解析中...' : '立即解析并搜索'}</button>
        </div>
      </div>
    </div>
  );
}
