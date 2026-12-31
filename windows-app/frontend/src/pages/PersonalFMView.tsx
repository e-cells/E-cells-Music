import { useEffect, useMemo, useRef, useState } from 'preact/hooks';
import {
  LyricLine, PlayerState, Track, coverProxyUrl, formatQualityLabel, formatTime, isTrackLiked, progressStore,
} from '../api/client';
import { Icon } from '../components/Icons';

export type FMMode = 'normal' | 'familiar' | 'small';

const MODE_META: Record<FMMode, { label: string; desc: string; min: number; max: number }> = {
  normal: { label: '默认漫游', desc: '私人漫游 · 懂你的随机电台', min: 94.0, max: 102.0 },
  familiar: { label: '熟悉旋律', desc: '熟悉旋律 · 偏爱常听与红心风味', min: 88.5, max: 95.5 },
  small: { label: '小众发现', desc: '小众发现 · 探索未知宝藏好歌', min: 101.5, max: 107.8 },
};

export const FM_MODE_META = MODE_META;

export function calcTrackFrequency(track: Track | null | undefined, mode: FMMode): number {
  const { min, max } = MODE_META[mode] || MODE_META.normal;
  if (!track) return Number(((min + max) / 2).toFixed(1));
  const seed = String(track.hash || track.id || track.title || '');
  let h = 2166136261;
  for (let i = 0; i < seed.length; i++) {
    h ^= seed.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  const ratio = ((h >>> 0) % 1000) / 1000;
  return Number((min + ratio * (max - min)).toFixed(1));
}

function sameTrack(a?: Track | null, b?: Track | null): boolean {
  if (!a || !b) return false;
  const ka = String(a.hash || a.id || '').toLowerCase();
  const kb = String(b.hash || b.id || '').toLowerCase();
  return Boolean(ka && kb && ka === kb);
}

const DIAL_TICKS = Array.from({ length: 41 }, (_, i) => i);

export function PersonalFMView({
  mode,
  songs,
  activeTrack,
  nextTrack,
  history,
  loading,
  fmActive,
  player,
  lyrics,
  lyricsLoading,
  lyricOffsetMs,
  favSet,
  onChangeMode,
  onTogglePlay,
  onNextTrack,
  onTuneRandom,
  onDislike,
  onToggleFavorite,
  onDownload,
  onOpenMV,
  onReplayHistory,
  onSeek,
  seekLockUntilRef,
  desktopLyricsEnabled,
  onToggleDesktopLyrics,
  onChangeQuality,
  onOpenEffects,
  onToggleMute,
  onChangeVolume,
}: {
  mode: FMMode;
  songs: Track[];
  activeTrack: Track | null;
  nextTrack: Track | null;
  history: Track[];
  loading: boolean;
  fmActive: boolean;
  player: PlayerState | null;
  lyrics: LyricLine[];
  /** 换曲后新词尚未到达：显示「正在加载歌词」而非「暂无歌词」。 */
  lyricsLoading: boolean;
  lyricOffsetMs: number;
  favSet: Set<string>;
  onChangeMode: (m: FMMode) => void;
  onTogglePlay: () => void;
  onNextTrack: () => void;
  onTuneRandom: () => void;
  onDislike: () => void;
  onToggleFavorite: (t: Track) => void;
  onDownload: (t: Track) => void;
  onOpenMV: (t: Track) => void;
  onReplayHistory: (t: Track) => void;
  onSeek: (ms: number) => void;
  seekLockUntilRef: { current: number };
  desktopLyricsEnabled: boolean;
  onToggleDesktopLyrics: () => void;
  onChangeQuality: (q: string) => void;
  onOpenEffects: () => void;
  onToggleMute: () => void;
  onChangeVolume: (volPct: number) => void;
}) {
  const [vinylMode, setVinylMode] = useState(true);
  const [showHistory, setShowHistory] = useState(false);
  const [coverFailed, setCoverFailed] = useState(false);
  const [tuning, setTuning] = useState(false);
  const [snap, setSnap] = useState(() => progressStore.get());
  const [seekingMs, setSeekingMs] = useState<number | null>(null);
  const [localVol, setLocalVol] = useState<number | null>(null);
  const lyricScrollRef = useRef<HTMLDivElement>(null);
  const tuneTimerRef = useRef<any>(null);
  const volTimerRef = useRef<any>(null);
  const prevTrackKeyRef = useRef('');

  const isThisTrackPlaying = Boolean(fmActive && player?.playing && sameTrack(player?.currentTrack, activeTrack));
  const isThisTrackLoaded = Boolean(fmActive && sameTrack(player?.currentTrack, activeTrack));
  // 本频道曲目已交给播放器但仍在缓冲（后端 Buffering=true、Playing=false）：
  // 起播在途，此时任何点按都是「用户想播放」，重复 toggle 会被后端理解成
  // 「想要暂停」，导致加载完成后不出声（用户感知为「点了播放没反应」）。
  const isThisTrackBuffering = Boolean(isThisTrackLoaded && player?.buffering && !player?.playing);

  useEffect(() => progressStore.subscribe(() => {
    setSnap(progressStore.get());
  }), []);

  useEffect(() => {
    const k = String(activeTrack?.hash || activeTrack?.id || '');
    setCoverFailed(false);
    if (prevTrackKeyRef.current && k && prevTrackKeyRef.current !== k) {
      setTuning(true);
      if (tuneTimerRef.current) clearTimeout(tuneTimerRef.current);
      tuneTimerRef.current = setTimeout(() => {
        tuneTimerRef.current = null;
        setTuning(false);
      }, 280);
    }
    prevTrackKeyRef.current = k;
  }, [activeTrack?.hash, activeTrack?.id]);

  useEffect(() => () => {
    if (tuneTimerRef.current) clearTimeout(tuneTimerRef.current);
    if (volTimerRef.current) clearTimeout(volTimerRef.current);
  }, []);

  const freq = useMemo(() => calcTrackFrequency(activeTrack, mode), [activeTrack?.hash, activeTrack?.id, activeTrack?.title, mode]);
  const needlePct = Math.max(4, Math.min(96, ((freq - 88) / 20) * 92 + 4));

  const adjPos = (isThisTrackLoaded ? (snap.positionMs || player?.positionMs || 0) : 0) + lyricOffsetMs;
  const displayDur = isThisTrackLoaded ? (snap.durationMs || player?.durationMs || activeTrack?.durationMs || 0) : (activeTrack?.durationMs || 0);
  const displayPos = seekingMs ?? (isThisTrackLoaded ? (snap.positionMs || player?.positionMs || 0) : 0);
  const maxDur = Math.max(displayDur, 1);

  let activeLyricIdx = -1;
  if (isThisTrackLoaded && lyrics.length > 0) {
    for (let i = 0; i < lyrics.length; i++) {
      if (adjPos >= lyrics[i].timeMs) activeLyricIdx = i;
      else break;
    }
  }

  useEffect(() => {
    if (!isThisTrackLoaded || activeLyricIdx < 0 || !lyricScrollRef.current) return;
    const container = lyricScrollRef.current;
    const el = container.children[activeLyricIdx] as HTMLElement | undefined;
    if (el) {
      const targetTop = el.offsetTop - (container.clientHeight - el.clientHeight) / 2;
      container.scrollTo({ top: Math.max(0, targetTop), behavior: 'smooth' });
    }
  }, [activeLyricIdx, isThisTrackLoaded]);

  const liked = activeTrack ? isTrackLiked(activeTrack, favSet) : false;
  const coverUrl = activeTrack ? coverProxyUrl(activeTrack.coverUrl, activeTrack.localPath) : '';
  const hasCover = Boolean(activeTrack && (activeTrack.coverUrl || activeTrack.localPath) && !coverFailed);

  return (
    <div class="fm-shell">
      <div class="fm-console">
        {/* Top Broadcast Header */}
        <div class="fm-header">
          <div class="fm-header-left">
            <div class={`fm-onair ${isThisTrackPlaying ? 'live' : ''}`}>
              <span class="fm-onair-dot" />
              <span class="tabular">{isThisTrackPlaying ? 'ON AIR' : 'STANDBY'}</span>
            </div>

            <div class="fm-freq-readout tabular">
              <span class="fm-freq-prefix">FM</span>
              <span class="fm-freq-num">{freq.toFixed(1)}</span>
              <span class="fm-freq-unit">MHz</span>
            </div>

            <span class="fm-header-sep" />

            <div class={`fm-signal ${isThisTrackPlaying ? 'playing' : ''}`}>
              <div class="fm-eq-bars" aria-hidden="true">
                <span class="fm-eq-bar b1" />
                <span class="fm-eq-bar b2" />
                <span class="fm-eq-bar b3" />
                <span class="fm-eq-bar b4" />
              </div>
              <span class="fm-channel-desc">{MODE_META[mode].desc}</span>
            </div>
          </div>

          <div class="fm-header-right">
            <div class="fm-mode-group" role="tablist" aria-label="FM 调频频道">
              {(['normal', 'familiar', 'small'] as FMMode[]).map((m) => (
                <button
                  key={m}
                  type="button"
                  role="tab"
                  aria-selected={mode === m}
                  class={`fm-mode-btn ${mode === m ? 'active' : ''}`}
                  onClick={() => onChangeMode(m)}
                >
                  {MODE_META[m].label}
                </button>
              ))}
            </div>

            <button
              type="button"
              class={`fm-history-btn ${showHistory ? 'active' : ''}`}
              title="查看本次刚听过的广播曲目"
              onClick={() => setShowHistory((v) => !v)}
            >
              <Icon name="clock" size={14} />
              <span>刚听过</span>
              {history.length > 0 && <span class="fm-history-count tabular">{history.length}</span>}
            </button>
          </div>
        </div>

        {/* Main Broadcast Stage */}
        <div class="fm-stage">
          {/* Left: Turntable / Cover + Analog Dial + Radio Controls */}
          <div class="fm-deck">
            <div class="fm-deck-top">
              <span class="fm-pool-hint tabular">
                {loading && songs.length === 0
                  ? '正在搜索电台信号...'
                  : songs.length > 0
                    ? `信号良好 · 缓冲 ${songs.length} 首`
                    : '电台待机'}
              </span>
              <button
                type="button"
                class="fm-style-btn"
                onClick={() => setVinylMode((v) => !v)}
              >
                {vinylMode ? '切换方封' : '切换黑胶'}
              </button>
            </div>

            <div class={`fm-artwork-wrap ${tuning ? 'switching' : ''}`}>
              {vinylMode ? (
                <div class="fm-vinyl-stage">
                  <div class={`fm-vinyl-disc ${isThisTrackPlaying ? 'spinning' : ''}`}>
                    {hasCover ? (
                      <img src={coverUrl} alt="" onError={() => setCoverFailed(true)} />
                    ) : (
                      <div class="fm-art-fallback">
                        <Icon name="radio" size={34} />
                      </div>
                    )}
                  </div>
                  <div class={`fm-tonearm ${isThisTrackPlaying ? 'engaged' : ''}`} aria-hidden="true">
                    <svg width="56" height="96" viewBox="0 0 56 96" fill="none">
                      <circle cx="42" cy="14" r="9" fill="#d4d4d8" stroke="#71717a" stroke-width="2" />
                      <circle cx="42" cy="14" r="3" fill="#52525b" />
                      <path d="M40 22 L28 66 L16 80" stroke="#a1a1aa" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round" />
                      <rect x="10" y="76" width="9" height="14" rx="2" transform="rotate(32 10 76)" fill="#52525b" />
                    </svg>
                  </div>
                </div>
              ) : (
                <div class="fm-square-art">
                  {hasCover ? (
                    <img src={coverUrl} alt="" onError={() => setCoverFailed(true)} />
                  ) : (
                    <div class="fm-art-fallback">
                      <Icon name="radio" size={44} />
                    </div>
                  )}
                </div>
              )}
            </div>

            {/* Interactive FM Tuning Dial */}
            <div class="fm-dial-section">
              <div class="fm-dial-meta">
                <span>点击刻度尺手动调台</span>
                <span class="tabular">{tuning ? '调频搜台中...' : (isThisTrackPlaying ? '已锁定信号' : '等待开播')}</span>
              </div>
              <div
                class="fm-dial-track"
                title="点击刻度尺任意位置随机调台"
                onClick={() => {
                  if (songs.length > 0) onTuneRandom();
                  else onTogglePlay();
                }}
              >
                <div class="fm-dial-ticks" aria-hidden="true">
                  {DIAL_TICKS.map((i) => (
                    <span
                      key={i}
                      class={`fm-dial-tick ${i % 8 === 0 ? 'major' : i % 4 === 0 ? 'mid' : ''}`}
                    />
                  ))}
                </div>
                <div class="fm-dial-labels tabular" aria-hidden="true">
                  <span>88</span><span>92</span><span>96</span><span>100</span><span>104</span><span>108</span>
                </div>
                <div class="fm-dial-needle" style={{ left: `${needlePct}%` }}>
                  <span class="fm-dial-needle-head" />
                </div>
              </div>
            </div>

            {/* 5 Core Radio Action Controls */}
            <div class="fm-controls">
              <button
                type="button"
                class="fm-ctrl-btn"
                title="不感兴趣 · 切到下一首并减少类似推荐"
                disabled={!activeTrack}
                onClick={onDislike}
              >
                <Icon name="trash" size={16} />
              </button>

              <button
                type="button"
                class={`fm-ctrl-btn ${liked ? 'liked' : ''}`}
                title={liked ? '取消喜欢' : '收藏到「我喜欢的音乐」'}
                disabled={!activeTrack}
                onClick={() => activeTrack && onToggleFavorite(activeTrack)}
              >
                <Icon name={liked ? 'heart-fill' : 'heart'} size={17} />
              </button>

              <button
                type="button"
                class={`fm-play-fab ${isThisTrackBuffering ? 'loading' : ''}`}
                title={isThisTrackBuffering ? '正在加载...' : (isThisTrackPlaying ? '暂停广播' : '开始收听广播')}
                disabled={isThisTrackBuffering}
                onClick={onTogglePlay}
              >
                <Icon name={isThisTrackBuffering ? 'refresh' : (isThisTrackPlaying ? 'pause' : 'play')} size={22} />
              </button>

              <button
                type="button"
                class="fm-ctrl-btn primary-text"
                title="下一首 · 切换频道曲目"
                disabled={songs.length === 0 && !activeTrack}
                onClick={onNextTrack}
              >
                <Icon name="next" size={17} />
              </button>

              <button
                type="button"
                class="fm-ctrl-btn"
                title="下载当前歌曲"
                disabled={!activeTrack}
                onClick={() => activeTrack && onDownload(activeTrack)}
              >
                <Icon name="download" size={16} />
              </button>
            </div>
          </div>

          {/* Right: Track Info + Synced Lyrics + Up Next Cue */}
          <div class="fm-info-pane">
            <div class="fm-track-head">
              <div class="fm-track-titles">
                <div class="fm-track-title-row">
                  <h2 class="fm-track-title">{activeTrack?.title || (loading ? '正在调频搜台...' : '私人漫游 FM')}</h2>
                  {isThisTrackLoaded && player?.quality && (
                    <span class="fm-badge">{formatQualityLabel(player.quality)}</span>
                  )}
                  {activeTrack?.mvHash && (
                    <button
                      type="button"
                      class="fm-badge clickable"
                      title="观看 MV"
                      onClick={() => onOpenMV(activeTrack)}
                    >
                      MV
                    </button>
                  )}
                </div>
                <div class="fm-track-sub">
                  <span>{activeTrack?.artist || '不知道听什么时，打开收音机随缘听一首'}</span>
                  {activeTrack?.albumName && (
                    <>
                      <span class="fm-dot">·</span>
                      <span class="fm-album-name">专辑：{activeTrack.albumName}</span>
                    </>
                  )}
                </div>
              </div>
            </div>

            <div class="fm-lyrics" ref={lyricScrollRef}>
              {!activeTrack ? (
                <div class="fm-lyrics-empty">
                  {loading ? '正在为你搜寻私人电台信号...' : '点击左侧播放键，开启你的私人漫游广播'}
                </div>
              ) : !isThisTrackLoaded ? (
                <div class="fm-lyrics-empty">
                  点击左侧红色播放键或刻度尺，立即收听这首电台推荐
                </div>
              ) : lyrics.length === 0 ? (
                <div class="fm-lyrics-empty">
                  {lyricsLoading ? '正在加载歌词...' : '纯音乐或暂无同步歌词，请静心聆听电台旋律'}
                </div>
              ) : (
                lyrics.map((ln, idx) => (
                  <div
                    key={`${ln.timeMs}_${idx}`}
                    class={`fm-lyric-line ${idx === activeLyricIdx ? 'active' : ''}`}
                    onClick={() => onSeek(ln.timeMs)}
                  >
                    <div>{ln.text}</div>
                    {ln.translation && <div class="fm-lyric-sub">{ln.translation}</div>}
                    {!ln.translation && ln.romanization && <div class="fm-lyric-sub">{ln.romanization}</div>}
                  </div>
                ))
              )}
            </div>

            <div class="fm-upnext">
              <div class="fm-upnext-left">
                <span class="fm-upnext-tag">即将播报</span>
                <span class="fm-upnext-text">
                  {nextTrack ? `${nextTrack.title} - ${nextTrack.artist}` : (loading ? '正在准备下一首...' : '持续探索下一首好歌')}
                </span>
              </div>
              {nextTrack && (
                <button type="button" class="fm-upnext-btn" onClick={onNextTrack}>
                  立即切到这首 →
                </button>
              )}
            </div>

            {/* Lightweight Recent Played Drawer */}
            {showHistory && (
              <div class="fm-history-drawer">
                <div class="fm-history-head">
                  <div>
                    <div class="fm-history-title">刚听过的广播曲目</div>
                    <div class="fm-history-sub">仅保留本次会话电台记录，点击可立即回放</div>
                  </div>
                  <button type="button" class="btn btn-sm" onClick={() => setShowHistory(false)}>收起</button>
                </div>
                <div class="fm-history-list">
                  {history.length === 0 ? (
                    <div class="fm-lyrics-empty" style={{ marginTop: 48 }}>切歌后这里会记录刚听过的曲目</div>
                  ) : (
                    history.map((item, idx) => (
                      <div
                        key={`${item.hash || item.id}_${idx}`}
                        class={`fm-history-row ${sameTrack(item, activeTrack) ? 'current' : ''}`}
                        onClick={() => {
                          onReplayHistory(item);
                          setShowHistory(false);
                        }}
                      >
                        <span class="fm-history-name">
                          {item.title}
                          <span class="fm-history-artist"> - {item.artist}</span>
                        </span>
                        <span class="fm-history-freq tabular">FM {calcTrackFrequency(item, mode).toFixed(1)}</span>
                      </div>
                    ))
                  )}
                </div>
              </div>
            )}
          </div>
        </div>

        {/* Integrated Radio Console Bottom Bar (Replaces Global PlayerBar in FM Mode) */}
        <div class="fm-footer">
          <div class="fm-footer-progress tabular">
            <span class="fm-footer-time">{formatTime(displayPos)}</span>
            <input
              class="slider"
              type="range"
              min={0}
              max={maxDur}
              value={Math.min(displayPos, maxDur)}
              disabled={!isThisTrackLoaded || !displayDur}
              onInput={(e) => {
                seekLockUntilRef.current = Date.now() + 2000;
                setSeekingMs(Number(e.currentTarget.value));
              }}
              onChange={(e) => {
                const val = Number(e.currentTarget.value);
                setSeekingMs(null);
                onSeek(val);
              }}
            />
            <span class="fm-footer-time">{formatTime(displayDur)}</span>
          </div>

          <div class="fm-footer-tools">
            <button
              type="button"
              class={`icon-btn ${desktopLyricsEnabled ? 'active' : ''}`}
              title="桌面悬浮歌词"
              style={{ fontSize: 12, fontWeight: 700 }}
              onClick={onToggleDesktopLyrics}
            >
              词
            </button>
            <select
              class="source-pill"
              value={player?.quality || '320'}
              onChange={(e) => onChangeQuality(e.currentTarget.value)}
            >
              <option value="128">标准</option>
              <option value="320">高品 HQ</option>
              <option value="flac">无损 SQ</option>
            </select>
            <button type="button" class="icon-btn" title="音效与 10 段均衡器" onClick={onOpenEffects}>
              <Icon name="eq" size={16} />
            </button>
            <button type="button" class="icon-btn" title="静音/恢复" onClick={onToggleMute}>
              <Icon name={player?.effects?.muted ? 'mute' : 'volume'} size={16} />
            </button>
            <input
              class="slider fm-vol-slider"
              type="range"
              min={0}
              max={100}
              value={localVol ?? Math.round((player?.effects?.volume ?? 0.8) * 100)}
              onInput={(e) => {
                const v = Number(e.currentTarget.value);
                setLocalVol(v);
                if (volTimerRef.current) clearTimeout(volTimerRef.current);
                volTimerRef.current = setTimeout(() => {
                  volTimerRef.current = null;
                  onChangeVolume(v);
                  setLocalVol(null);
                }, 80);
              }}
            />
          </div>
        </div>
      </div>
    </div>
  );
}
