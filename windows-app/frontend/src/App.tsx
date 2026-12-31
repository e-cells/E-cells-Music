import { useEffect, useMemo, useRef, useState } from 'preact/hooks';
import {
  AppSettings, LyricLine, MVItem, MVQualityOption, PlayerState, Track,
  api, connectSSE, coverProxyUrl, downloadBus, extractKuGouDetailHashes, extractKuGouMVArray, extractKuGouMVUrls, extractSongArray, formatPlayCount, formatQualityLabel, formatTime, getSongSelectKey, isTrackLiked, progressStore,
} from './api/client';
import { Icon } from './components/Icons';
import { SongTable } from './components/SongTable';
import { EffectsModal, ImmersivePlayer, ImportPlaylistModal, LoginModal, QueueDrawer } from './components/Overlays';
import { DownloadsView, HistoryStatsView, IdentifyView, LocalMusicView, MVPlayerView, SettingsView, WebDAVView } from './pages/LibraryViews';
import { FM_MODE_META, FMMode, PersonalFMView, calcTrackFrequency } from './pages/PersonalFMView';
import { UserCenterView } from './pages/UserCenterView';

type NavKey = 'discover' | 'fm' | 'rank' | 'radio' | 'mv' | 'favorites' | 'local' | 'downloads' | 'history' | 'cloud' | 'webdav' | 'identify' | 'settings' | 'search' | 'playlist' | 'mvplayer' | 'profile';

function PlaylistThumb({ pic, name }: { pic?: string; name?: string }) {
  const [failed, setFailed] = useState(false);
  const cleanPic = typeof pic === 'string' ? pic.trim() : '';
  const isLike = name === '我喜欢' || name === '我喜欢的音乐';

  useEffect(() => {
    setFailed(false);
  }, [cleanPic]);

  if (cleanPic && !failed) {
    return (
      <img
        class="side-pl-icon"
        src={coverProxyUrl(cleanPic)}
        alt=""
        onError={() => setFailed(true)}
      />
    );
  }
  return (
    <span class="side-pl-icon side-pl-icon-fallback">
      <Icon name={isLike ? 'heart' : 'playlist'} size={13} />
    </span>
  );
}

function isLikedPlaylistObj(pl: any): boolean {
  if (!pl) return false;
  return Number(pl.is_def) === 2 || String(pl.name || '').trim() === '我喜欢';
}

function resolvePlaylistNumericId(pl: any): string {
  if (!pl) return '';
  for (const cand of [pl.listid, pl.list_create_listid]) {
    const s = String(cand ?? '').trim();
    if (/^\d+$/.test(s) && s !== '0') return s;
  }
  const gid = String(pl.global_collection_id || '');
  const m = gid.match(/^collection_\d+_\d+_(\d+)_\d+$/);
  return m ? m[1] : '';
}

function trackKey(t: { hash?: string; id?: string }): string {
  return String(t.hash || t.id || '').toLowerCase();
}

/// 本地播放历史条目（Go `audio.Track` 形态）转为前端 Track，供「熟悉旋律」兑底使用。
function normalizeHistoryTrack(raw: any): Track | null {
  if (!raw || typeof raw !== 'object') return null;
  const hash = String(raw.hash || raw.Hash || '').trim();
  if (!hash) return null;
  return {
    id: String(raw.id || raw.albumAudioId || hash),
    hash,
    title: String(raw.title || '未知歌曲'),
    artist: String(raw.artist || '未知歌手'),
    albumName: String(raw.albumName || ''),
    albumId: String(raw.albumId || ''),
    albumAudioId: String(raw.albumAudioId || ''),
    coverUrl: String(raw.coverUrl || ''),
    durationMs: Number(raw.durationMs || 0),
    source: String(raw.source || 'kugou'),
    mvHash: String(raw.mvHash || ''),
    localPath: raw.localPath ? String(raw.localPath) : undefined,
  };
}

function ProgressBar({
  enabled,
  fallbackDurationMs,
  onCommitSeek,
  seekLockUntilRef,
}: {
  enabled: boolean;
  fallbackDurationMs: number;
  onCommitSeek: (ms: number) => void;
  seekLockUntilRef: { current: number };
}) {
  const [snap, setSnap] = useState(() => progressStore.get());
  const [seekingMs, setSeekingMs] = useState<number | null>(null);

  useEffect(() => progressStore.subscribe(() => {
    setSnap(progressStore.get());
  }), []);

  const dur = snap.durationMs || fallbackDurationMs || 0;
  const maxDur = Math.max(dur, 1);
  const pos = seekingMs ?? snap.positionMs ?? 0;

  return (
    <div class="progress-row tabular">
      <span>{formatTime(pos)}</span>
      <input
        class="slider"
        type="range"
        min={0}
        max={maxDur}
        value={Math.min(pos, maxDur)}
        disabled={!enabled || !dur}
        onInput={(e) => {
          seekLockUntilRef.current = Date.now() + 2000;
          setSeekingMs(Number(e.currentTarget.value));
        }}
        onChange={(e) => {
          const val = Number(e.currentTarget.value);
          setSeekingMs(null);
          onCommitSeek(val);
        }}
      />
      <span>{formatTime(dur)}</span>
    </div>
  );
}

export function App() {
  const [nav, setNav] = useState<NavKey>('discover');
  const prevNavRef = useRef<NavKey>('mv');
  const [discoverTab, setDiscoverTab] = useState<'rec' | 'playlists' | 'newsongs'>('rec');
  const [searchSource, setSearchSource] = useState<'kugou' | 'netease'>('kugou');
  const [searchTab, setSearchTab] = useState<'song' | 'mv'>('song');
  const [searchInput, setSearchInput] = useState('');
  const [searchKeyword, setSearchKeyword] = useState('');
  const [searchOpen, setSearchOpen] = useState(false);
  const [hotWords, setHotWords] = useState<string[]>([]);
  const [searchHistory, setSearchHistory] = useState<string[]>([]);
  const [searchResults, setSearchResults] = useState<Track[]>([]);
  const [searchLoading, setSearchLoading] = useState(false);
  const [searchSongPage, setSearchSongPage] = useState(1);
  const [searchSongHasMore, setSearchSongHasMore] = useState(false);
  const [searchMVs, setSearchMVs] = useState<MVItem[]>([]);
  const [searchMvLoading, setSearchMvLoading] = useState(false);
  const [searchMvPage, setSearchMvPage] = useState(1);
  const [searchMvHasMore, setSearchMvHasMore] = useState(false);
  const [searchBatchMode, setSearchBatchMode] = useState(false);
  const [selectedSongKeys, setSelectedSongKeys] = useState<Set<string>>(() => new Set());
  const [selectedMvKeys, setSelectedMvKeys] = useState<Set<string>>(() => new Set());
  const searchLoadedSongSigRef = useRef('');
  const searchLoadedMvSigRef = useRef('');
  const searchMvReqRef = useRef(0);

  const [player, setPlayer] = useState<PlayerState | null>(null);
  const [lyrics, setLyrics] = useState<LyricLine[]>([]);
  // 换曲时后端会先广播 loading 空词再推送新词：加载期显示「正在加载歌词」而非「暂无歌词」
  const [lyricsLoading, setLyricsLoading] = useState(false);
  const [eqPresets, setEqPresets] = useState<any[]>([]);
  const [effectProfiles, setEffectProfiles] = useState<any[]>([]);
  const [eqBandsHz, setEqBandsHz] = useState<number[]>([]);
  const [settings, setSettings] = useState<AppSettings | null>(null);
  const [appMeta, setAppMeta] = useState<any>(null);
  const [isMaximized, setIsMaximized] = useState(false);

  const [auth, setAuth] = useState<any>({ loggedIn: false, session: {}, accounts: [] });
  const [userProfile, setUserProfile] = useState<any>(null);
  const [userVip, setUserVip] = useState<any>(null);
  const [vipRecord, setVipRecord] = useState<any>(null);
  const [profileRefreshing, setProfileRefreshing] = useState(false);
  const [claimingVip, setClaimingVip] = useState(false);
  const [userPlaylists, setUserPlaylists] = useState<any[]>([]);
  const [localFavorites, setLocalFavorites] = useState<Track[]>([]);
  const [cloudFavorites, setCloudFavorites] = useState<Track[]>([]);
  const [likedPlaylist, setLikedPlaylist] = useState<any>(null);
  const [loadingFavorites, setLoadingFavorites] = useState(false);

  // Discover & catalog state
  const [dailySongs, setDailySongs] = useState<Track[]>([]);
  const [recPlaylists, setRecPlaylists] = useState<any[]>([]);
  const [newSongs, setNewSongs] = useState<Track[]>([]);
  const [ranks, setRanks] = useState<any[]>([]);
  const [fmRadios, setFmRadios] = useState<any[]>([]);
  const [personalFmSongs, setPersonalFmSongs] = useState<Track[]>([]);
  const [loadingPersonalFm, setLoadingPersonalFm] = useState(false);
  const [fmMode, setFmMode] = useState<FMMode>('normal');
  const [fmActive, setFmActive] = useState(false);
  const [fmPlayingMode, setFmPlayingMode] = useState<FMMode | null>(null);
  const [fmCursor, setFmCursor] = useState(0);
  const [fmHistory, setFmHistory] = useState<Track[]>([]);
  const fmReqIdRef = useRef(0);
  const fmModeRef = useRef<FMMode>('normal');
  const fmActiveRef = useRef(false);
  const fmPlayingModeRef = useRef<FMMode | null>(null);
  const fmActivePoolRef = useRef<Track[]>([]);
  // playFMList 在途的目标曲目 key：后端尚未切歌前 player.currentTrack 仍是上一首（如启动
  // 恢复的上次播放），FM 同步 effect 据此忽略陈旧曲目，不误判为「用户点了别的歌」而退出漫游。
  const fmPendingKeyRef = useRef('');
  const fmDislikedRef = useRef<Set<string>>(new Set());
  const [mvCategory, setMvCategory] = useState('华语');
  const [mvList, setMvList] = useState<any[]>([]);
  const seekLockUntilRef = useRef(0);
  const likedReqRef = useRef(0);
  const mvReqRef = useRef(0);
  const searchReqRef = useRef(0);
  const playlistReqRef = useRef(0);
  const mvOpenReqRef = useRef(0);
  const toastTimerRef = useRef<any>(null);
  const blurTimerRef = useRef<any>(null);
  const volThrottleRef = useRef<any>(null);
  const preloadTimerRef = useRef<any>(null);
  const playlistCacheRef = useRef<Map<string, Track[]>>(new Map());
  const dailySongsRef = useRef<Track[]>([]);
  const newSongsRef = useRef<Track[]>([]);
  const ranksRef = useRef<any[]>([]);
  const fmRadiosRef = useRef<any[]>([]);
  const mvListRef = useRef<any[]>([]);
  const personalFmRef = useRef<Track[]>([]);
  const cloudSongsRef = useRef<Track[]>([]);
  const loggedInRef = useRef(false);
  const [localVol, setLocalVol] = useState<number | null>(null);
  const [cloudSongs, setCloudSongs] = useState<Track[]>([]);
  const [activePlaylist, setActivePlaylist] = useState<{ id?: string; title: string; cover?: string; songs: Track[]; loading?: boolean } | null>(null);
  const [mvQueue, setMvQueue] = useState<MVItem[]>([]);
  const [mvIndex, setMvIndex] = useState(0);
  const [mvPlayUrls, setMvPlayUrls] = useState<string[]>([]);
  const [mvQualities, setMvQualities] = useState<MVQualityOption[]>([]);
  const [mvSelectedQuality, setMvSelectedQuality] = useState('');
  const [mvPlayLoading, setMvPlayLoading] = useState(false);
  const [mvPlayError, setMvPlayError] = useState('');
  const [pbCoverFailed, setPbCoverFailed] = useState(false);

  // Overlays & modals
  const [showImmersive, setShowImmersive] = useState(false);
  const [immersiveTab, setImmersiveTab] = useState<'lyrics' | 'comments'>('lyrics');
  const [showQueue, setShowQueue] = useState(false);
  const [showEffects, setShowEffects] = useState(false);
  const [showLogin, setShowLogin] = useState(false);
  const [showImport, setShowImport] = useState(false);
  const [toastMsg, setToastMsg] = useState('');

  useEffect(() => {
    const onFsChange = () => {
      const entering = Boolean(document.fullscreenElement);
      api('/api/window/action', {
        method: 'POST',
        body: JSON.stringify({ action: entering ? 'fullscreen_enter' : 'fullscreen_exit' }),
      }).catch(() => {});
    };
    document.addEventListener('fullscreenchange', onFsChange);
    return () => {
      document.removeEventListener('fullscreenchange', onFsChange);
    };
  }, []);

  useEffect(() => { dailySongsRef.current = dailySongs; }, [dailySongs]);
  useEffect(() => { newSongsRef.current = newSongs; }, [newSongs]);
  useEffect(() => { ranksRef.current = ranks; }, [ranks]);
  useEffect(() => { fmRadiosRef.current = fmRadios; }, [fmRadios]);
  useEffect(() => { mvListRef.current = mvList; }, [mvList]);
  useEffect(() => { personalFmRef.current = personalFmSongs; }, [personalFmSongs]);
  useEffect(() => { fmModeRef.current = fmMode; }, [fmMode]);
  useEffect(() => { fmActiveRef.current = fmActive; }, [fmActive]);
  useEffect(() => { fmPlayingModeRef.current = fmPlayingMode; }, [fmPlayingMode]);
  useEffect(() => { cloudSongsRef.current = cloudSongs; }, [cloudSongs]);
  useEffect(() => { loggedInRef.current = Boolean(auth.loggedIn); }, [auth.loggedIn]);
  useEffect(() => () => {
    if (toastTimerRef.current) clearTimeout(toastTimerRef.current);
    if (blurTimerRef.current) clearTimeout(blurTimerRef.current);
    if (volThrottleRef.current) clearTimeout(volThrottleRef.current);
    if (preloadTimerRef.current) clearTimeout(preloadTimerRef.current);
  }, []);

  const toast = (msg: string) => {
    setToastMsg(msg);
    if (toastTimerRef.current) clearTimeout(toastTimerRef.current);
    toastTimerRef.current = setTimeout(() => {
      toastTimerRef.current = null;
      setToastMsg('');
    }, 2800);
  };

  const navigateTo = (nextNav: NavKey) => {
    setShowImmersive(false);
    if (nav === 'mvplayer' && nextNav !== 'mvplayer') {
      mvOpenReqRef.current++;
      setMvPlayLoading(false);
      if (document.fullscreenElement) {
        document.exitFullscreen().catch(() => {});
      }
    }
    setNav(nextNav);
  };

  const pauseAudioIfActive = () => {
    if (player?.playing || player?.buffering) {
      api<PlayerState>('/api/player/pause', { method: 'POST' }).then(setPlayer).catch(() => {});
    }
  };

  const applyTheme = (st: AppSettings) => {
    document.documentElement.setAttribute('data-theme', st.themeMode === 'dark' ? 'dark' : 'light');
    document.documentElement.setAttribute('data-skin', st.skin || 'netease');
    document.documentElement.style.setProperty('--font-scale', String(st.fontScale || 1));
  };

  const fetchAllPlaylistSongs = async (
    gid: string,
    onProgress: (songs: Track[]) => void,
    isStale: () => boolean,
  ): Promise<Track[]> => {
    const all: Track[] = [];
    const seen = new Set<string>();
    const pageSize = 100;
    let beginIdx = 0;

    for (let round = 0; round < 100; round++) {
      if (isStale()) return all;
      const r = await api(`/api/kg/playlist/track/all?id=${encodeURIComponent(gid)}&begin_idx=${beginIdx}&pagesize=${pageSize}`);
      if (isStale()) return all;

      const rawArr = Array.isArray(r)
        ? r
        : (r?.songs || r?.list || r?.lists || r?.info || r?.data?.songs || r?.data?.list || []);
      const rawLen = Array.isArray(rawArr) ? rawArr.length : 0;
      if (rawLen === 0) break;

      const batch = extractSongArray(r);
      let added = 0;
      for (const item of batch) {
        const k = trackKey(item);
        if (k && !seen.has(k)) {
          seen.add(k);
          all.push(item);
          added++;
        }
      }
      if (added > 0) {
        onProgress([...all]);
      }
      beginIdx += rawLen;

      const totalHint = Number(r?.count || r?.total || r?.data?.count || 0);
      if (totalHint > 0 && beginIdx >= totalHint) break;
      if (added === 0 && rawLen < pageSize) break;
    }
    return all;
  };

  const loadLikedPlaylistSongs = async (pl: any) => {
    const reqId = ++likedReqRef.current;
    const gid = String(pl?.global_collection_id || pl?.listid || '');
    if (!gid) {
      setCloudFavorites([]);
      return;
    }
    setLoadingFavorites(true);
    try {
      const all = await fetchAllPlaylistSongs(
        gid,
        (partial) => {
          if (reqId === likedReqRef.current) setCloudFavorites(partial);
        },
        () => reqId !== likedReqRef.current,
      );
      if (reqId === likedReqRef.current) {
        setCloudFavorites(all);
      }
    } catch {
      // keep previous cloudFavorites on transient error
    } finally {
      if (reqId === likedReqRef.current) {
        setLoadingFavorites(false);
      }
    }
  };

  const loadAuthAndUser = async () => {
    try {
      const a = await api('/api/auth/session');
      setAuth(a);
      if (a.loggedIn) {
        const [u, v, rec] = await Promise.all([
          api('/api/kg/user/detail').catch(() => null),
          api('/api/kg/user/vip/detail').catch(() => null),
          api('/api/kg/youth/month/vip/record').catch(() => null),
        ]);
        if (u) setUserProfile(u);
        if (v) setUserVip(v);
        if (rec) setVipRecord(rec);

        const vipData = (v?.data && typeof v.data === 'object') ? v.data : (v || {});
        const busiVip = Array.isArray(vipData.busi_vip) ? vipData.busi_vip : [];
        const isVip = Number(vipData.is_vip) === 1
          || Boolean(vipData.isSuperVip)
          || Boolean(vipData.isConceptVip)
          || busiVip.some((it: any) => Number(it?.is_vip) === 1);

        if (u) {
          const uData = (u?.data && typeof u.data === 'object') ? u.data : u;
          api('/api/auth/accounts/save', {
            method: 'POST',
            body: JSON.stringify({
              userid: a.session.userid,
              nickname: uData?.nickname || a.session.userid,
              avatar: uData?.pic || '',
              is_vip: isVip,
              session: a.session,
            }),
          }).then((saved) => {
            if (saved?.accounts) {
              setAuth((prev: any) => ({ ...prev, accounts: saved.accounts }));
            }
          }).catch(() => {});
        }

        api('/api/kg/user/playlist?page=1&pagesize=200').then((p) => {
          const lists = p?.info || p?.lists || [];
          setUserPlaylists(lists);
          const liked = lists.find(isLikedPlaylistObj) || null;
          setLikedPlaylist(liked);
          if (liked) {
            loadLikedPlaylistSongs(liked);
          } else {
            likedReqRef.current++;
            setCloudFavorites([]);
          }
        }).catch(() => {});
        // 登录后后台静默预加载酷狗云盘
        loadCloudSongs(true);
      } else {
        likedReqRef.current++;
        setUserProfile(null);
        setUserVip(null);
        setVipRecord(null);
        setUserPlaylists([]);
        setLikedPlaylist(null);
        setCloudFavorites([]);
        setCloudSongs([]);
      }
    } catch {
      // ignore startup session error
    }
  };

  const handleRefreshProfile = async () => {
    if (profileRefreshing) return;
    setProfileRefreshing(true);
    try {
      await loadAuthAndUser();
      toast('个人资料与会员信息已同步');
    } finally {
      setProfileRefreshing(false);
    }
  };

  const handleClaimVip = async () => {
    if (claimingVip) return;
    setClaimingVip(true);
    try {
      const res = await api('/api/vip/claim', { method: 'POST' });
      if (res?.record) setVipRecord(res.record);
      if (res?.state) {
        setAuth((prev: any) => ({ ...prev, vipClaim: res.state }));
      }
      toast(res?.message || '签到请求已提交');
      // 刷新最新会员有效期与签到记录
      const [v, rec] = await Promise.all([
        api('/api/kg/user/vip/detail').catch(() => null),
        api('/api/kg/youth/month/vip/record').catch(() => null),
      ]);
      if (v) setUserVip(v);
      if (rec) setVipRecord(rec);
    } catch (e: any) {
      toast(e.message || '签到失败');
    } finally {
      setClaimingVip(false);
    }
  };

  const handleSwitchAccount = async (userid: string) => {
    try {
      await api('/api/auth/accounts/switch', { method: 'POST', body: JSON.stringify({ userid }) });
      await loadAuthAndUser();
      toast('已切换账号');
    } catch (e: any) {
      toast(e.message || '切换账号失败');
    }
  };

  const handleRemoveAccount = async (userid: string) => {
    try {
      const res = await api('/api/auth/accounts/remove', { method: 'POST', body: JSON.stringify({ userid }) });
      if (res?.accounts) {
        setAuth((prev: any) => ({ ...prev, accounts: res.accounts }));
      }
      toast('已从本地列表移除该账号');
    } catch (e: any) {
      toast(e.message || '移除失败');
    }
  };

  const handleLogout = async () => {
    try {
      await api('/api/kg/login/logout', { method: 'POST' });
      await loadAuthAndUser();
      navigateTo('discover');
      toast('已退出登录');
    } catch (e: any) {
      toast(e.message || '退出登录失败');
    }
  };

  const loadDiscover = async () => {
    api('/api/kg/top/playlist?category_id=0&page=1').then((r) => setRecPlaylists(r?.special_list || r?.info || r?.lists || [])).catch(() => {});
    api('/api/kg/top/song?type=21608&page=1').then((r) => setNewSongs(extractSongArray(r))).catch(() => {});
    api('/api/kg/recommend/songs').then((r) => setDailySongs(extractSongArray(r))).catch(() => {});
    api('/api/kg/search/hot').then((r) => {
      const cats = r?.list || [];
      const kws: string[] = [];
      for (const c of cats) {
        for (const k of (c.keywords || [])) {
          if (k.keyword) kws.push(k.keyword);
        }
      }
      setHotWords(kws.slice(0, 14));
    }).catch(() => {});
  };

  useEffect(() => {
    const syncCoreState = () => {
      api('/api/player/state').then((res) => {
        setPlayer(res.state);
        if (res.state) {
          progressStore.set(res.state.positionMs || 0, res.state.durationMs || 0);
        }
        setLyrics(res.lyrics || []);
        setLyricsLoading(false);
        setEqPresets(res.eqPresets || []);
        setEffectProfiles(res.effectProfiles || []);
        setEqBandsHz(res.eqBandsHz || []);
      }).catch(() => {});
      api('/api/settings').then((res) => {
        setSettings(res.settings);
        setAppMeta(res.app);
        setIsMaximized(Boolean(res.app?.maximized));
        applyTheme(res.settings);
      }).catch(() => {});
    };

    syncCoreState();
    api('/api/favorites').then((res) => setLocalFavorites(res.favorites || [])).catch(() => {});
    api('/api/search/history').then((res) => setSearchHistory(res.items || [])).catch(() => {});
    loadAuthAndUser();
    loadDiscover();

    // 首屏渲染完成后错峰后台静默预加载其它高频页面（私人 FM、排行榜、精选电台、MV 精选）
    const runBackgroundPreload = () => {
      if (ranksRef.current.length === 0) loadRanks(true);
      if (fmRadiosRef.current.length === 0) loadFmRadios(true);
      if (mvListRef.current.length === 0) loadMvCategory('华语', true);
      if (personalFmRef.current.length === 0 && fmReqIdRef.current === 0) {
        loadPersonalFM({ autoPlay: false, silent: true });
      }
      if (loggedInRef.current && cloudSongsRef.current.length === 0) {
        loadCloudSongs(true);
      }
    };
    preloadTimerRef.current = setTimeout(() => {
      preloadTimerRef.current = null;
      runBackgroundPreload();
    }, 450);

    const onOnline = () => {
      if (dailySongsRef.current.length === 0 || newSongsRef.current.length === 0) {
        loadDiscover();
      }
      runBackgroundPreload();
    };
    window.addEventListener('online', onOnline);

    const es = connectSSE((ev, data) => {
      if (ev === 'player_state') {
        setPlayer(data);
        if (data && Date.now() >= seekLockUntilRef.current) {
          progressStore.set(data.positionMs || 0, data.durationMs || 0);
        }
      } else if (ev === 'player_progress') {
        if (Date.now() < seekLockUntilRef.current) return;
        progressStore.set(data.positionMs || 0, data.durationMs || 0);
      } else if (ev === 'lyrics') {
        setLyrics(data.lines || []);
        setLyricsLoading(Boolean(data.loading));
      } else if (ev === 'settings') {
        setSettings(data);
        applyTheme(data);
      } else if (ev === 'window_state') {
        setIsMaximized(Boolean(data?.maximized));
      } else if (ev === 'download_task') {
        downloadBus.emit(data);
      }
    }, syncCoreState);
    return () => {
      window.removeEventListener('online', onOnline);
      es.close();
    };
  }, []);

  const loadRanks = async (silent = false) => {
    try {
      const r = await api('/api/kg/rank/list?withsong=1');
      setRanks(r?.info || []);
    } catch (e: any) {
      if (!silent) toast(e.message);
    }
  };

  const loadFmRadios = async (silent = false) => {
    try {
      const r = await api('/api/kg/fm/recommend');
      const list = Array.isArray(r) ? r : (r?.data || r?.list || r?.info || []);
      setFmRadios(list);
    } catch (e: any) {
      if (!silent) toast(e.message);
    }
  };

  const loadMvCategory = async (cat: string, silent = false) => {
    const reqId = ++mvReqRef.current;
    setMvCategory(cat);
    try {
      const r = await api(`/api/kg/search?keywords=${encodeURIComponent(cat)}&type=mv&page=1&pagesize=24`);
      if (reqId !== mvReqRef.current) return;
      const items = Array.isArray(r) ? r : (r?.lists || r?.list || r?.info || []);
      setMvList(items);
    } catch (e: any) {
      if (!silent && reqId === mvReqRef.current) toast(e.message);
    }
  };

  const loadCloudSongs = async (silent = false) => {
    try {
      const r = await api('/api/kg/user/cloud?page=1&pagesize=100');
      const list = extractSongArray(r?.data?.list || r?.list || r).map((s) => {
        let title = s.title.replace(/\.(mp3|flac|wav|ogg|m4a|aac|wma)$/i, '');
        if (s.artist && title.startsWith(`${s.artist} - `)) {
          title = title.slice(s.artist.length + 3).trim();
        }
        return { ...s, title: title || s.title, source: 'cloud' };
      });
      setCloudSongs(list);
    } catch (e: any) {
      if (!silent) toast(e.message);
    }
  };

  useEffect(() => {
    if (nav === 'rank' && ranks.length === 0) {
      loadRanks(false);
    } else if (nav === 'radio' && fmRadios.length === 0) {
      loadFmRadios(false);
    } else if (nav === 'mv' && mvList.length === 0) {
      loadMvCategory(mvCategory, false);
    } else if (nav === 'cloud' && cloudSongs.length === 0) {
      loadCloudSongs(false);
    } else if (nav === 'profile' && auth.loggedIn) {
      Promise.all([
        api('/api/kg/user/vip/detail').catch(() => null),
        api('/api/kg/youth/month/vip/record').catch(() => null),
      ]).then(([v, rec]) => {
        if (v) setUserVip(v);
        if (rec) setVipRecord(rec);
      });
    }
  }, [nav]);

  const favorites = useMemo(() => {
    const out: Track[] = [];
    const seen = new Set<string>();
    for (const s of cloudFavorites) {
      const k = trackKey(s);
      if (k && !seen.has(k)) {
        seen.add(k);
        out.push(s);
      }
    }
    for (const s of localFavorites) {
      const k = trackKey(s);
      if (k && !seen.has(k)) {
        seen.add(k);
        out.push(s);
      }
    }
    return out;
  }, [cloudFavorites, localFavorites]);

  const favSet = useMemo(() => {
    const set = new Set<string>();
    for (const f of favorites) {
      if (f.hash) {
        set.add(f.hash);
        set.add(f.hash.toLowerCase());
      }
      if (f.id) {
        set.add(f.id);
        set.add(f.id.toLowerCase());
      }
    }
    return set;
  }, [favorites]);

  const likedBadgeCount = useMemo(() => {
    if (favorites.length > 0) return favorites.length;
    const cloudCnt = Number(likedPlaylist?.count || 0);
    return cloudCnt > 0 ? cloudCnt : 0;
  }, [favorites.length, likedPlaylist?.count]);

  const saveSettings = async (next: AppSettings) => {
    setSettings(next);
    applyTheme(next);
    try {
      const res = await api('/api/settings', { method: 'POST', body: JSON.stringify(next) });
      setSettings(res.settings);
    } catch (e: any) { toast(e.message); }
  };

  const exitFmState = () => {
    setFmActive(false);
    fmActiveRef.current = false;
    setFmPlayingMode(null);
    fmPlayingModeRef.current = null;
    fmActivePoolRef.current = [];
    fmPendingKeyRef.current = '';
  };

  const playList = async (songs: Track[], index: number) => {
    exitFmState();
    try {
      const st = await api<PlayerState>('/api/player/play', { method: 'POST', body: JSON.stringify({ queue: songs, index }) });
      setPlayer(st);
    } catch (e: any) { toast(e.message); }
  };

  const playFMList = async (songs: Track[], index: number, targetMode: FMMode = fmModeRef.current) => {
    if (!songs.length) return;
    const safeIdx = Math.max(0, Math.min(index, songs.length - 1));
    const wasActive = fmActiveRef.current;
    const pendingKey = trackKey(songs[safeIdx]);
    fmPendingKeyRef.current = pendingKey;
    setFmActive(true);
    fmActiveRef.current = true;
    setFmPlayingMode(targetMode);
    fmPlayingModeRef.current = targetMode;
    fmActivePoolRef.current = [...songs];
    if (fmModeRef.current === targetMode) {
      setFmCursor(safeIdx);
    }
    try {
      const st = await api<PlayerState>('/api/player/play', { method: 'POST', body: JSON.stringify({ queue: songs, index: safeIdx }) });
      setPlayer(st);
    } catch (e: any) {
      toast(e.message);
      // 本次调用负责首次激活漫游却没能起播：播放器里仍是普通曲目，回退漫游态保持一致
      if (!wasActive) exitFmState();
    } finally {
      if (fmPendingKeyRef.current === pendingKey) fmPendingKeyRef.current = '';
    }
  };

  const playSingle = async (track: Track) => {
    exitFmState();
    try {
      const st = await api<PlayerState>('/api/player/play', { method: 'POST', body: JSON.stringify({ track }) });
      setPlayer(st);
    } catch (e: any) { toast(e.message); }
  };

  const appendTracksToQueue = async (tracks: Track[]) => {
    if (!tracks.length) return;
    try {
      const st = await api<PlayerState>('/api/player/queue/append', {
        method: 'POST',
        body: JSON.stringify({ tracks }),
      });
      setPlayer(st);
      toast(`已将 ${tracks.length} 首歌曲加入播放队列`);
    } catch (e: any) { toast(e.message); }
  };

  const fetchSearchSongs = async (kw: string, src: 'kugou' | 'netease', page = 1, append = false) => {
    const reqId = ++searchReqRef.current;
    const pageSize = 30;
    if (!append) {
      setSearchResults([]);
      setSearchSongPage(1);
      setSearchSongHasMore(false);
    }
    setSearchLoading(true);
    try {
      let list: Track[] = [];
      if (src === 'netease') {
        const offset = (page - 1) * pageSize;
        const r = await api(`/api/netease/search?keywords=${encodeURIComponent(kw)}&limit=${pageSize}&offset=${offset}`);
        if (reqId !== searchReqRef.current) return;
        list = r.songs || [];
      } else {
        const r = await api(`/api/kg/search?keywords=${encodeURIComponent(kw)}&type=song&page=${page}&pagesize=${pageSize}`);
        if (reqId !== searchReqRef.current) return;
        list = extractSongArray(r);
      }
      searchLoadedSongSigRef.current = `${src}::${kw}`;
      setSearchSongPage(page);
      setSearchSongHasMore(list.length >= pageSize);
      setSearchResults((prev) => (append ? [...prev, ...list] : list));
    } catch (e: any) {
      if (reqId === searchReqRef.current) toast(e.message);
    } finally {
      if (reqId === searchReqRef.current) setSearchLoading(false);
    }
  };

  const fetchSearchMVs = async (kw: string, src: 'kugou' | 'netease', page = 1, append = false) => {
    const reqId = ++searchMvReqRef.current;
    const pageSize = 24;
    if (!append) {
      setSearchMVs([]);
      setSearchMvPage(1);
      setSearchMvHasMore(false);
    }
    setSearchMvLoading(true);
    try {
      let list: MVItem[] = [];
      if (src === 'netease') {
        const offset = (page - 1) * pageSize;
        const r = await api(`/api/netease/search/mv?keywords=${encodeURIComponent(kw)}&limit=${pageSize}&offset=${offset}`);
        if (reqId !== searchMvReqRef.current) return;
        list = r.mvs || [];
      } else {
        const r = await api(`/api/kg/search?keywords=${encodeURIComponent(kw)}&type=mv&page=${page}&pagesize=${pageSize}`);
        if (reqId !== searchMvReqRef.current) return;
        list = extractKuGouMVArray(r);
      }
      searchLoadedMvSigRef.current = `${src}::${kw}`;
      setSearchMvPage(page);
      setSearchMvHasMore(list.length >= pageSize);
      setSearchMVs((prev) => (append ? [...prev, ...list] : list));
    } catch (e: any) {
      if (reqId === searchMvReqRef.current) toast(e.message);
    } finally {
      if (reqId === searchMvReqRef.current) setSearchMvLoading(false);
    }
  };

  const doSearch = async (kw: string, src = searchSource, tab = searchTab) => {
    const q = kw.trim();
    if (!q) return;
    setSearchInput(q);
    setSearchKeyword(q);
    setSearchOpen(false);
    navigateTo('search');
    setSearchBatchMode(false);
    setSelectedSongKeys(new Set());
    setSelectedMvKeys(new Set());
    const sig = `${src}::${q}`;
    if (searchLoadedSongSigRef.current !== sig) {
      setSearchResults([]);
      setSearchSongHasMore(false);
    }
    if (searchLoadedMvSigRef.current !== sig) {
      setSearchMVs([]);
      setSearchMvHasMore(false);
    }
    api('/api/search/history', { method: 'POST', body: JSON.stringify({ keyword: q }) }).then((r) => setSearchHistory(r.items || [])).catch(() => {});
    if (tab === 'mv') {
      await fetchSearchMVs(q, src, 1, false);
    } else {
      await fetchSearchSongs(q, src, 1, false);
    }
  };

  const switchSearchTab = (nextTab: 'song' | 'mv') => {
    if (nextTab === searchTab) return;
    setSearchTab(nextTab);
    setSearchBatchMode(false);
    setSelectedSongKeys(new Set());
    setSelectedMvKeys(new Set());
    const q = (searchKeyword || searchInput).trim();
    if (!q) return;
    const sig = `${searchSource}::${q}`;
    if (nextTab === 'mv' && searchLoadedMvSigRef.current !== sig) {
      fetchSearchMVs(q, searchSource, 1, false);
    } else if (nextTab === 'song' && searchLoadedSongSigRef.current !== sig) {
      fetchSearchSongs(q, searchSource, 1, false);
    }
  };

  const openKuGouPlaylist = async (gid: string, title: string, cover?: string) => {
    const reqId = ++playlistReqRef.current;
    navigateTo('playlist');
    const cached = playlistCacheRef.current.get(gid);
    if (cached && cached.length > 0) {
      setActivePlaylist({ id: gid, title, cover, songs: cached, loading: false });
      return;
    }
    setActivePlaylist({ id: gid, title, cover, songs: [], loading: true });
    try {
      const all = await fetchAllPlaylistSongs(
        gid,
        (partial) => {
          if (reqId === playlistReqRef.current) {
            setActivePlaylist({ id: gid, title, cover, songs: partial, loading: true });
          }
        },
        () => reqId !== playlistReqRef.current,
      );
      if (all.length > 0) {
        playlistCacheRef.current.set(gid, all);
      }
      if (reqId === playlistReqRef.current) {
        setActivePlaylist({ id: gid, title, cover, songs: all, loading: false });
      }
    } catch (e: any) {
      if (reqId === playlistReqRef.current) {
        setActivePlaylist((prev) => (prev ? { ...prev, loading: false } : prev));
        toast(e.message);
      }
    }
  };

  const openRank = async (rank: any) => {
    const reqId = ++playlistReqRef.current;
    navigateTo('playlist');
    setActivePlaylist({ title: rank.rankname || '排行榜', cover: rank.imgurl?.replace('{size}', '400'), songs: [] });
    try {
      const r = await api(`/api/kg/rank/audio?rankid=${rank.rankid}&rank_cid=${rank.rank_cid || 0}&page=1&pagesize=50`);
      if (reqId !== playlistReqRef.current) return;
      setActivePlaylist({ title: rank.rankname || '排行榜', cover: rank.imgurl?.replace('{size}', '400'), songs: extractSongArray(r) });
    } catch (e: any) {
      if (reqId === playlistReqRef.current) toast(e.message);
    }
  };

  const formatNetEaseResLabel = (r: number) => {
    if (r >= 1080) return '1080P 超清';
    if (r >= 720) return '720P 高清';
    if (r >= 480) return '480P 标清';
    return `${r}P 流畅`;
  };

  const resolveMVPlay = async (
    item: MVItem,
    preferredQualityKey?: string,
    existingQualities?: MVQualityOption[],
  ): Promise<{ urls: string[]; qualities: MVQualityOption[]; selectedKey: string }> => {
    // 网易云 MV：支持按清晰度 r 获取播放链接
    if (item.source === 'netease' || item.mvHash.startsWith('netease_mv_')) {
      const id = item.mvHash.replace(/^netease_mv_/, '') || item.id;
      const rParam = preferredQualityKey ? Number(preferredQualityKey) : 0;
      const qs = new URLSearchParams({ id });
      if (rParam > 0) qs.set('r', String(rParam));
      if (!existingQualities || existingQualities.length === 0) qs.set('withResolutions', '1');
      const res = await api(`/api/netease/mv/url?${qs.toString()}`);
      const u = String(res?.url || '').trim();
      const actualR = Number(res?.r || rParam || 0);
      let qualities: MVQualityOption[] = existingQualities ? [...existingQualities] : [];
      if (Array.isArray(res?.resolutions) && res.resolutions.length > 0) {
        qualities = res.resolutions.map((br: number) => ({
          key: String(br),
          label: formatNetEaseResLabel(br),
          bitrate: br,
        }));
      }
      if (!qualities.length && actualR > 0) {
        qualities = [{ key: String(actualR), label: formatNetEaseResLabel(actualR), bitrate: actualR }];
      }
      const selectedKey = actualR > 0 ? String(actualR) : (qualities[0]?.key || '');
      return { urls: u ? [u] : [], qualities, selectedKey };
    }

    // 酷狗 MV：若选择的是已缓存的直链分档，直接复用
    if (preferredQualityKey && existingQualities) {
      const chosen = existingQualities.find((q) => q.key === preferredQualityKey);
      if (chosen?.urls && chosen.urls.length > 0) {
        return { urls: chosen.urls, qualities: existingQualities, selectedKey: chosen.key };
      }
      if (chosen?.hash) {
        const res = await api(`/api/kg/video/url?hash=${encodeURIComponent(chosen.hash)}`);
        const extracted = extractKuGouMVUrls(res, chosen.hash);
        if (extracted.urls.length > 0) {
          return { urls: extracted.urls, qualities: existingQualities, selectedKey: chosen.key };
        }
      }
    }

    // 并发拉取默认 hash 播放地址 + 详情接口补全多清晰度 hash
    const mergedHashes: Record<string, string> = { ...(item.resolutionHashes || {}) };
    const detailPromise = /^\d+$/.test(item.id)
      ? api(`/api/kg/video/detail?id=${encodeURIComponent(item.id)}`).then(extractKuGouDetailHashes).catch(() => ({}))
      : Promise.resolve({} as Record<string, string>);

    const primaryPromise = item.mvHash
      ? api(`/api/kg/video/url?hash=${encodeURIComponent(item.mvHash)}`).then((r) => extractKuGouMVUrls(r, item.mvHash)).catch(() => ({ urls: [] as string[], qualities: [] as MVQualityOption[] }))
      : Promise.resolve({ urls: [] as string[], qualities: [] as MVQualityOption[] });

    const [detailHashes, primary] = await Promise.all([detailPromise, primaryPromise]);
    for (const [k, v] of Object.entries(detailHashes)) {
      if (v && !mergedHashes[k]) mergedHashes[k] = v;
    }

    const labelMap: Record<string, string> = { shd: '1080P 超清', uhd: '超清蓝光', hd: '720P 高清', sd: '480P 标清' };
    const qualities: MVQualityOption[] = [...primary.qualities];
    for (const qk of ['shd', 'hd', 'sd']) {
      const h = mergedHashes[qk];
      if (h && !qualities.some((q) => q.key === qk)) {
        qualities.push({ key: qk, label: labelMap[qk] || qk.toUpperCase(), hash: h });
      }
    }

    let urls = [...primary.urls];
    let selectedKey = primary.qualities[0]?.key || '';

    // 默认 hash 未取到地址时，自动按清晰度档位降级尝试其它 hash
    if (urls.length === 0) {
      for (const qk of ['hd', 'sd', 'shd']) {
        const h = mergedHashes[qk];
        if (!h || h.toLowerCase() === item.mvHash.toLowerCase()) continue;
        try {
          const r = await api(`/api/kg/video/url?hash=${encodeURIComponent(h)}`);
          const ex = extractKuGouMVUrls(r, h);
          if (ex.urls.length > 0) {
            urls = ex.urls;
            selectedKey = qk;
            break;
          }
        } catch { /* try next tier */ }
      }
    }

    if (!selectedKey && qualities.length > 0) {
      const matched = qualities.find((q) => q.hash && q.hash.toLowerCase() === item.mvHash.toLowerCase());
      selectedKey = matched?.key || qualities[0].key;
    }
    if (urls.length > 0 && qualities.length === 0) {
      qualities.push({ key: 'default', label: '标准画质', hash: item.mvHash, urls });
      selectedKey = 'default';
    }
    return { urls, qualities, selectedKey };
  };

  const playMVAtIndex = async (queue: MVItem[], idx: number, skipCount = 0, preferredQualityKey?: string) => {
    if (!queue.length || idx < 0 || idx >= queue.length) return;
    const reqId = ++mvOpenReqRef.current;
    const item = queue[idx];
    const isQualitySwitch = Boolean(preferredQualityKey);
    setMvIndex(idx);
    if (!isQualitySwitch) {
      setMvPlayUrls([]);
      setMvQualities([]);
      setMvSelectedQuality('');
    }
    setMvPlayError('');
    setMvPlayLoading(true);
    try {
      const resolved = await resolveMVPlay(item, preferredQualityKey, isQualitySwitch ? mvQualities : undefined);
      if (reqId !== mvOpenReqRef.current) return;
      if (!resolved.urls.length) {
        throw new Error('未获取到 MV 播放地址');
      }
      setMvPlayUrls(resolved.urls);
      setMvQualities(resolved.qualities);
      setMvSelectedQuality(resolved.selectedKey);
      setMvPlayLoading(false);
    } catch (e: any) {
      if (reqId !== mvOpenReqRef.current) return;
      setMvPlayLoading(false);
      if (!isQualitySwitch && idx + 1 < queue.length && skipCount < 5) {
        toast(`「${item.title}」无法播放，已自动跳过`);
        playMVAtIndex(queue, idx + 1, skipCount + 1);
      } else {
        setMvPlayError(e?.message || '未获取到 MV 播放地址');
        toast(e?.message || '未获取到 MV 播放地址');
      }
    }
  };

  const openMVQueue = async (items: MVItem[], startIndex = 0) => {
    if (!items.length) return;
    const safeIdx = Math.max(0, Math.min(startIndex, items.length - 1));
    pauseAudioIfActive();
    setShowImmersive(false);
    setShowQueue(false);
    if (nav !== 'mvplayer') prevNavRef.current = nav;
    setMvQueue(items);
    navigateTo('mvplayer');
    await playMVAtIndex(items, safeIdx, 0);
  };

  const openMVForSong = async (song: Track) => {
    if (!song.mvHash) return;
    const isNetEase = song.source === 'netease' || song.mvHash.startsWith('netease_mv_');
    const item: MVItem = {
      id: song.mvHash.replace(/^netease_mv_/, '') || song.id,
      mvHash: song.mvHash,
      title: song.title,
      artist: song.artist,
      coverUrl: song.coverUrl || '',
      durationMs: song.durationMs || 0,
      source: isNetEase ? 'netease' : 'kugou',
    };
    await openMVQueue([item], 0);
  };

  // 「熟悉旋律」多级兜底（与 Android 端一致）：本地播放历史/红心种子优先 + AI 相似扩散交错，再兜底 normal 流，
  // 确保未登录或画像冷启动时点击「熟悉旋律」始终有熟悉风味的曲目可听。
  const loadFamiliarFallbackSongs = async (): Promise<Track[]> => {
    const fallback: Track[] = [];
    let localHistory: Track[] = [];
    try {
      const res = await api('/api/history');
      const historyItems: any[] = Array.isArray(res?.history) ? res.history : [];
      localHistory = historyItems
        .map((h: any) => (h?.track ? normalizeHistoryTrack(h.track) : null))
        .filter((t: Track | null): t is Track => Boolean(t && trackKey(t)));
    } catch {
      localHistory = [];
    }

    if (localHistory.length > 0) {
      // 红心优先排序，取前 8 个 albumAudioId 作为 AI 相似扩散种子。
      const likedKeys = new Set<string>();
      for (const f of favorites) {
        const k = trackKey(f);
        if (k) { likedKeys.add(k); likedKeys.add(k.toLowerCase()); }
      }
      const prioritized = [
        ...localHistory.filter((t) => likedKeys.has(String(trackKey(t)).toLowerCase())),
        ...localHistory.filter((t) => !likedKeys.has(String(trackKey(t)).toLowerCase())),
      ];
      const seeds = Array.from(new Set(
        prioritized
          .map((t) => String(t.albumAudioId || t.id || '').trim())
          .filter((id) => id && /^\d+$/.test(id)),
      )).slice(0, 8);

      let aiSongs: Track[] = [];
      if (seeds.length > 0) {
        try {
          const r = await api(`/api/kg/ai/recommend?album_audio_ids=${encodeURIComponent(seeds.join(','))}`);
          aiSongs = extractSongArray(r?.song_list || r?.data?.song_list || r);
        } catch {
          aiSongs = [];
        }
      }

      const shuffledHistory = [...localHistory].sort(() => Math.random() - 0.5);
      const maxLen = Math.max(shuffledHistory.length, aiSongs.length);
      for (let i = 0; i < maxLen; i++) {
        if (i < shuffledHistory.length) fallback.push(shuffledHistory[i]);
        if (i < aiSongs.length) fallback.push(aiSongs[i]);
      }
    }

    if (fallback.length === 0) {
      try {
        const normalBatch = await api('/api/kg/personal/fm?action=play&mode=normal');
        fallback.push(...extractSongArray(normalBatch?.song_list || normalBatch?.data?.song_list || normalBatch));
      } catch { /* 忽略，交给上层空态提示 */ }
    }

    return fallback;
  };

  const loadPersonalFM = async (opts?: { autoPlay?: boolean; silent?: boolean; mode?: FMMode; append?: boolean }) => {
    const autoPlay = Boolean(opts?.autoPlay);
    const silent = Boolean(opts?.silent);
    const append = Boolean(opts?.append);
    const targetMode: FMMode = opts?.mode || fmModeRef.current || 'normal';
    const isForActiveQueue = Boolean(fmActiveRef.current && fmPlayingModeRef.current === targetMode);
    const reqId = ++fmReqIdRef.current;
    setLoadingPersonalFm(true);
    // 重拉（切频道/重置）：先清空当前浏览池，避免请求期间或新频道返回空时残留上一频道的曲目
    if (!append && fmModeRef.current === targetMode) {
      setPersonalFmSongs([]);
      setFmCursor(0);
    }

    const sourcePool = append
      ? (isForActiveQueue ? fmActivePoolRef.current : personalFmRef.current)
      : [];
    const baseList = [...sourcePool];
    const targetCount = append ? baseList.length + 30 : 60;
    const collected: Track[] = [...baseList];
    const seen = new Set<string>([
      ...fmDislikedRef.current,
      ...baseList.map((s) => trackKey(s)).filter(Boolean),
    ]);

    const appendBatch = (batch: Track[]): Track[] => {
      const added: Track[] = [];
      for (const s of batch) {
        if (collected.length >= targetCount) break;
        const k = trackKey(s);
        if (k && !seen.has(k)) {
          seen.add(k);
          collected.push(s);
          added.push(s);
        }
      }
      return added;
    };

    const commitPoolState = (list: Track[]) => {
      if (fmModeRef.current === targetMode) {
        setPersonalFmSongs(list);
      }
      if (fmActiveRef.current && fmPlayingModeRef.current === targetMode) {
        fmActivePoolRef.current = list;
      }
    };

    const syncAppendToGlobalQueue = (addedTracks: Track[]) => {
      if (
        !addedTracks.length ||
        !fmActiveRef.current ||
        fmPlayingModeRef.current !== targetMode ||
        reqId !== fmReqIdRef.current
      ) {
        return;
      }
      api<PlayerState>('/api/player/queue/append', {
        method: 'POST',
        body: JSON.stringify({ tracks: addedTracks }),
      }).then(setPlayer).catch(() => {});
    };

    try {
      const first = await api(`/api/kg/personal/fm?action=play&mode=${encodeURIComponent(targetMode)}`);
      if (reqId !== fmReqIdRef.current) return;
      const firstList = extractSongArray(first?.song_list || first?.data?.song_list || first);
      const firstAdded = appendBatch(firstList);
      if (collected.length === 0 && targetMode === 'familiar') {
        // 「熟悉旋律」画像冷启动兼容：本地常听历史/红心种子 AI 相似扩散 → normal 默认流多级兜底。
        const familiarFallback = await loadFamiliarFallbackSongs();
        if (reqId !== fmReqIdRef.current) return;
        appendBatch(familiarFallback);
      }
      if (collected.length === 0 && targetMode === 'small') {
        // 「小众发现」上游空数据（未登录/画像冷启动）：回退 normal 默认流，保证切频道必有歌可播，
        // 否则用户感知为「点了频道不切歌」。
        try {
          const normalBatch = await api('/api/kg/personal/fm?action=play&mode=normal');
          if (reqId !== fmReqIdRef.current) return;
          appendBatch(extractSongArray(normalBatch?.song_list || normalBatch?.data?.song_list || normalBatch));
        } catch { /* 忽略，交给下方空态提示 */ }
      }
      if (collected.length === 0) {
        if (!silent) toast('私人 FM 暂无推荐，请稍后再试');
        return;
      }
      commitPoolState([...collected]);
      if (!append && fmModeRef.current === targetMode) setFmCursor(0);
      if (autoPlay) {
        playFMList([...collected], 0, targetMode);
      } else if (append && firstAdded.length > 0) {
        syncAppendToGlobalQueue(firstAdded);
      }

      // 后台并发补足电台缓冲池，若当前频道正在漫游播放则同步追加至全局播放队列
      let emptyRounds = 0;
      const maxRounds = append ? 3 : 6;
      for (let round = 0; round < maxRounds && collected.length < targetCount; round++) {
        if (reqId !== fmReqIdRef.current) return;
        const results = await Promise.all(
          Array.from({ length: 3 }, () =>
            api(`/api/kg/personal/fm?action=play&mode=${encodeURIComponent(targetMode)}`).catch(() => null),
          ),
        );
        if (reqId !== fmReqIdRef.current) return;
        const roundAdded: Track[] = [];
        for (const r of results) {
          if (!r || collected.length >= targetCount) continue;
          roundAdded.push(...appendBatch(extractSongArray(r?.song_list || r?.data?.song_list || r)));
        }
        if (roundAdded.length > 0) {
          emptyRounds = 0;
          commitPoolState([...collected]);
          syncAppendToGlobalQueue(roundAdded);
        } else {
          emptyRounds++;
          if (emptyRounds >= 2) break;
        }
      }

      if (!append && collected.length < 20 && reqId === fmReqIdRef.current) {
        const fallbackAdded: Track[] = [];
        if (dailySongsRef.current.length > 0) fallbackAdded.push(...appendBatch(dailySongsRef.current));
        if (collected.length < 20 && newSongsRef.current.length > 0) fallbackAdded.push(...appendBatch(newSongsRef.current));
        if (fallbackAdded.length > 0) {
          commitPoolState([...collected]);
          syncAppendToGlobalQueue(fallbackAdded);
        }
      }
    } catch (e: any) {
      if (!silent) toast(e.message);
    } finally {
      if (reqId === fmReqIdRef.current) setLoadingPersonalFm(false);
    }
  };

  useEffect(() => {
    if (!fmActive || !player?.currentTrack) return;
    const curTrack = player.currentTrack;
    const curK = trackKey(curTrack);
    if (!curK) return;

    const activePool = fmActivePoolRef.current.length > 0 ? fmActivePoolRef.current : personalFmRef.current;
    const idx = activePool.findIndex((s) => trackKey(s) === curK);
    if (idx < 0) {
      // 起播在途（fmActive 刚置 true、后端尚未切到目标曲目）：currentTrack 仍是上一首非漫游
      // 曲目（如启动恢复的上次播放），不能据此退出漫游，等目标曲目到达后再校验。
      if (fmPendingKeyRef.current) return;
      exitFmState();
      return;
    }
    fmPendingKeyRef.current = '';

    setFmHistory((prev) => {
      if (prev.length > 0 && trackKey(prev[0]) === curK) return prev;
      return [curTrack, ...prev.filter((item) => trackKey(item) !== curK)].slice(0, 20);
    });

    if (fmPlayingModeRef.current === fmModeRef.current) {
      setFmCursor(idx);
    }
    if (activePool.length - idx <= 8 && !loadingPersonalFm && fmPlayingModeRef.current) {
      loadPersonalFM({ mode: fmPlayingModeRef.current, append: true, silent: true });
    }
  }, [fmActive, player?.currentTrack?.hash, player?.currentTrack?.id]);

  const isFmChannelLoaded = useMemo(() => {
    if (!fmActive || fmPlayingMode !== fmMode || !player?.currentTrack) return false;
    const curK = trackKey(player.currentTrack);
    return Boolean(curK && personalFmSongs.some((s) => trackKey(s) === curK));
  }, [fmActive, fmPlayingMode, fmMode, player?.currentTrack, personalFmSongs]);

  const isFmChannelPlaying = Boolean(isFmChannelLoaded && player?.playing);

  const fmDisplayTrack = useMemo(() => {
    if (isFmChannelLoaded && player?.currentTrack) return player.currentTrack;
    return personalFmSongs[fmCursor] || personalFmSongs[0] || null;
  }, [isFmChannelLoaded, player?.currentTrack, personalFmSongs, fmCursor]);

  const openPersonalFM = () => {
    navigateTo('fm');
    // 仅进入页面加载缓冲池，不自动起播：由用户点击页内播放钮/刻度尺开始漫游。
    if (personalFmSongs.length === 0 && !loadingPersonalFm) {
      loadPersonalFM({ mode: fmMode, autoPlay: false, silent: false });
    }
  };

  const fmNextTrack = useMemo(() => {
    if (personalFmSongs.length <= 1) return null;
    const curK = fmDisplayTrack ? trackKey(fmDisplayTrack) : '';
    const idx = curK ? personalFmSongs.findIndex((s) => trackKey(s) === curK) : fmCursor;
    const nextIdx = idx >= 0 ? (idx + 1) % personalFmSongs.length : 0;
    const cand = personalFmSongs[nextIdx];
    return cand && trackKey(cand) !== curK ? cand : null;
  }, [personalFmSongs, fmDisplayTrack, fmCursor]);

  // 收音机控制台页内播控：当前曲目已在全局播放器中时直接暂停/续播，否则从游标处起播
  const handleFmTogglePlay = () => {
    // 本频道曲目已交给播放器但仍在缓冲：起播在途，重复 toggle 会被后端理解成
    // 「想要暂停」（TogglePlayPause 的 Buffering 分支翻转 wantPaused），导致加载
    // 完成后不出声。UI 层已禁用加载态点按，这里再兜一道。
    if (fmActive && player?.currentTrack && fmDisplayTrack
      && trackKey(player.currentTrack) === trackKey(fmDisplayTrack)
      && player.buffering && !player.playing) {
      return;
    }
    if (fmActive && fmDisplayTrack && player?.currentTrack && trackKey(player.currentTrack) === trackKey(fmDisplayTrack)) {
      api('/api/player/toggle', { method: 'POST' }).then(setPlayer).catch((e: any) => toast(e.message));
      return;
    }
    if (personalFmSongs.length > 0) {
      const idx = Math.max(0, Math.min(fmCursor, personalFmSongs.length - 1));
      playFMList(personalFmSongs, idx, fmMode);
      return;
    }
    loadPersonalFM({ mode: fmMode, autoPlay: true, silent: false });
  };

  const handleFmNext = () => {
    if (personalFmSongs.length === 0) {
      loadPersonalFM({ mode: fmMode, autoPlay: true, silent: false });
      return;
    }
    const curK = fmDisplayTrack ? trackKey(fmDisplayTrack) : '';
    const idx = curK ? personalFmSongs.findIndex((s) => trackKey(s) === curK) : fmCursor;
    const nextIdx = idx >= 0 ? (idx + 1) % personalFmSongs.length : 0;
    playFMList(personalFmSongs, nextIdx, fmMode);
  };

  // 点击刻度尺随机调台：从缓冲池随机挑一首（避开当前曲）并 toast 播报新频率
  const handleFmTuneRandom = () => {
    if (personalFmSongs.length <= 1) {
      handleFmNext();
      return;
    }
    const curK = fmDisplayTrack ? trackKey(fmDisplayTrack) : '';
    let nextIdx = Math.floor(Math.random() * personalFmSongs.length);
    if (trackKey(personalFmSongs[nextIdx]) === curK) {
      nextIdx = (nextIdx + 1) % personalFmSongs.length;
    }
    const picked = personalFmSongs[nextIdx];
    playFMList(personalFmSongs, nextIdx, fmMode);
    toast(`手动调台 → FM ${calcTrackFrequency(picked, fmMode).toFixed(1)} · ${picked.title}`);
  };

  // 收音机「不感兴趣」：复用既有的垃圾反馈/移池/补池逻辑，若不喜欢的是正在播放的这首则立即切下一首
  const handleFmDislikeCurrent = () => {
    const target = fmDisplayTrack;
    if (!target) return;
    // 不喜欢的正是正在播放的这首：下面 playFMList 会整队替换后端队列，不能再单发
    // queue/remove——两者并发时 RemoveFromQueue 会自行起播下一首，轻则重复起播，
    // 重则顺序颠倒时旧索引正好落在刚起播的下一首上，导致连跳两首。
    const isPlayingTarget = Boolean(player?.currentTrack && trackKey(player.currentTrack) === trackKey(target));
    handleFmDislikeSong(target, { skipQueueSync: isPlayingTarget });
    if (isPlayingTarget) {
      const k = trackKey(target);
      const prevIdx = personalFmSongs.findIndex((s) => trackKey(s) === k);
      const remaining = personalFmSongs.filter((s) => trackKey(s) !== k);
      if (remaining.length > 0) {
        const nextIdx = prevIdx >= 0 ? prevIdx % remaining.length : 0;
        playFMList(remaining, nextIdx, fmPlayingMode || fmMode);
      }
    }
  };

  const handleFmDislikeSong = (target: Track, opts?: { skipQueueSync?: boolean }) => {
    if (!target) return;
    const k = trackKey(target);
    if (k) fmDislikedRef.current.add(k);
    const reportMode = isFmChannelLoaded && fmPlayingMode ? fmPlayingMode : fmMode;
    if (target.hash) {
      const q = new URLSearchParams({
        action: 'garbage',
        mode: reportMode,
        hash: target.hash,
      });
      if (target.albumAudioId) q.set('songid', target.albumAudioId);
      api(`/api/kg/personal/fm?${q.toString()}`).catch(() => {});
    }

    const remaining = personalFmSongs.filter((s) => trackKey(s) !== k);
    setPersonalFmSongs(remaining);
    if (fmCursor >= remaining.length && remaining.length > 0) {
      setFmCursor(remaining.length - 1);
    }
    if (fmActive && fmPlayingMode === fmMode) {
      fmActivePoolRef.current = remaining;
    }
    toast(`已标记「${target.title}」为不感兴趣，将减少类似推荐`);

    if (isFmChannelLoaded) {
      if (remaining.length === 0) {
        loadPersonalFM({ mode: fmMode, autoPlay: Boolean(player?.playing), silent: false });
        return;
      }
      if (!opts?.skipQueueSync && player?.queue?.length) {
        const qIdx = player.queue.findIndex((item) => trackKey(item) === k);
        if (qIdx >= 0) {
          api<PlayerState>('/api/player/queue/remove', {
            method: 'POST',
            body: JSON.stringify({ index: qIdx }),
          }).then(setPlayer).catch(() => {});
        }
      }
      if (remaining.length <= 8 && !loadingPersonalFm) {
        loadPersonalFM({ mode: fmMode, append: true, autoPlay: false, silent: true });
      }
    } else if (remaining.length <= 8 && !loadingPersonalFm) {
      loadPersonalFM({ mode: fmMode, append: remaining.length > 0, autoPlay: false, silent: true });
    }
  };

  const handleFmChangeMode = (nextMode: FMMode) => {
    if (nextMode === fmMode && personalFmSongs.length > 0) {
      // 再次点击当前频道（对齐 Flutter 版 / 网易云私人 FM）：本频道已在播放器中 → 切下一首；仅浏览未载入 → 立即起播本频道
      if (isFmChannelLoaded) handleFmNext();
      else playFMList(personalFmSongs, fmCursor, fmMode);
      return;
    }
    setFmMode(nextMode);
    fmModeRef.current = nextMode;
    toast(`已切换至「${FM_MODE_META[nextMode].label}」频道`);

    // 若切回后台正在播放的漫游频道，直接恢复该频道池并定位至当前曲目，无需重置请求
    if (fmActive && fmPlayingMode === nextMode && fmActivePoolRef.current.length > 0) {
      fmReqIdRef.current++;
      setLoadingPersonalFm(false);
      setPersonalFmSongs([...fmActivePoolRef.current]);
      const curK = player?.currentTrack ? trackKey(player.currentTrack) : '';
      const activeIdx = curK ? fmActivePoolRef.current.findIndex((s) => trackKey(s) === curK) : 0;
      setFmCursor(activeIdx >= 0 ? activeIdx : 0);
      return;
    }

    setFmCursor(0);
    // 漫游激活中切频道：新频道池就绪后自动切歌起播（对齐 Flutter 版）；待机时仅加载池，等用户点播
    loadPersonalFM({ mode: nextMode, autoPlay: fmActive, silent: false });
  };

  const handleFmReplayHistory = (track: Track) => {
    const k = trackKey(track);
    const idx = personalFmSongs.findIndex((s) => trackKey(s) === k);
    if (idx >= 0) {
      playFMList(personalFmSongs, idx, fmMode);
    } else {
      const nextPool = [track, ...personalFmSongs];
      setPersonalFmSongs(nextPool);
      playFMList(nextPool, 0, fmMode);
    }
  };

  const commitSeek = (ms: number) => {
    const dur = progressStore.get().durationMs || player?.durationMs || 0;
    const clamped = Math.max(0, dur > 0 ? Math.min(ms, dur) : ms);
    seekLockUntilRef.current = Date.now() + 350;
    progressStore.set(clamped, dur);
    api('/api/player/seek', { method: 'POST', body: JSON.stringify({ positionMs: clamped }) }).catch((e) => toast(e.message));
  };

  const enqueueNext = (t: Track) => {
    api('/api/player/queue/next', { method: 'POST', body: JSON.stringify(t) })
      .then(() => toast('已添加到下一首播放'))
      .catch((e) => toast(e.message));
  };

  const toggleFav = async (t: Track) => {
    const key = trackKey(t);
    const isCurrentlyLiked = isTrackLiked(t, favSet);
    const listId = resolvePlaylistNumericId(likedPlaylist);
    const canSyncCloud = Boolean(auth.loggedIn && listId && t.hash && t.source !== 'local' && t.source !== 'webdav');

    if (canSyncCloud) {
      try {
        if (isCurrentlyLiked) {
          const matched = cloudFavorites.find((s) => trackKey(s) === key);
          const fid = matched?.fileId || t.fileId;
          if (!fid) {
            toast('云端歌单尚未同步完成，请稍后重试');
            return;
          }
          await api('/api/kg/playlist/tracks/del', {
            method: 'POST',
            body: JSON.stringify({ listid: listId, file_ids: [fid] }),
          });
          setCloudFavorites((prev) => prev.filter((s) => trackKey(s) !== key));
          if (localFavorites.some((s) => trackKey(s) === key)) {
            api('/api/favorites', { method: 'POST', body: JSON.stringify(t) })
              .then((r) => setLocalFavorites(r.favorites || []))
              .catch(() => {});
          }
          toast('已从「我喜欢的音乐」移除');
        } else {
          const resp = await api('/api/kg/playlist/tracks/add', {
            method: 'POST',
            body: JSON.stringify({
              listId,
              songs: [{
                name: t.artist && t.artist !== '未知歌手' ? `${t.artist} - ${t.title}` : t.title,
                hash: t.hash,
                albumId: t.albumId || '0',
                mixSongId: t.albumAudioId || '0',
              }],
            }),
          });
          const addedFid = Number(resp?.info?.[0]?.fileid || 0);
          const nextTrack: Track = addedFid > 0 ? { ...t, fileId: addedFid } : t;
          setCloudFavorites((prev) => [nextTrack, ...prev.filter((s) => trackKey(s) !== key)]);
          toast('已加入「我喜欢的音乐」');
        }
        return;
      } catch (e: any) {
        toast(`同步云端「我喜欢」失败：${e.message}`);
        return;
      }
    }

    try {
      const r = await api('/api/favorites', { method: 'POST', body: JSON.stringify(t) });
      setLocalFavorites(r.favorites || []);
      toast(r.liked ? '已加入「我喜欢的音乐」' : '已取消喜欢');
    } catch (e: any) {
      toast(e.message);
    }
  };

  const startDownload = async (t: Track) => {
    const reqQ = settings?.downloadQuality || 'high';
    try {
      const task = await api('/api/downloads/start', { method: 'POST', body: JSON.stringify({ track: t, quality: reqQ }) });
      const actualQ = String(task?.quality || '');
      if (actualQ && actualQ !== 'original' && actualQ.toLowerCase() !== reqQ.toLowerCase()) {
        toast(`已加入下载：${t.title}（已自动降级为 ${formatQualityLabel(actualQ)}）`);
      } else {
        toast(`已加入下载队列：${t.title} (${formatQualityLabel(actualQ || reqQ)})`);
      }
    } catch (e: any) { toast(e.message); }
  };

  const triggerWindowAction = (action: 'minimize' | 'maximize' | 'close' | 'drag' | 'resize', edge?: string) => {
    api('/api/window/action', { method: 'POST', body: JSON.stringify({ action, edge }) }).catch(() => {});
  };

  const handleTopbarMouseDown = (e: MouseEvent) => {
    if (e.button !== 0 || appMeta?.windowMode === 'browser') return;
    const target = e.target as HTMLElement | null;
    if (target?.closest('button, input, select, a, .search-wrap, .account-chip, .win-controls, .brand')) return;
    if (e.detail === 2) {
      triggerWindowAction('maximize');
      return;
    }
    triggerWindowAction('drag');
  };

  const cycleMode = () => {
    const order: PlayerState['mode'][] = ['sequence', 'shuffle', 'repeat_one'];
    const next = order[(order.indexOf(player?.mode || 'sequence') + 1) % 3];
    api('/api/player/mode', { method: 'POST', body: JSON.stringify({ mode: next }) }).then(setPlayer).catch((e) => toast(e.message));
  };

  const cur = player?.currentTrack;
  const hasCurCover = Boolean(cur && (cur.coverUrl || cur.localPath));

  useEffect(() => {
    setPbCoverFailed(false);
  }, [cur?.hash, cur?.id, cur?.coverUrl, cur?.localPath]);

  useEffect(() => {
    if (!cur || nav === 'fm') {
      setShowImmersive(false);
    }
  }, [Boolean(cur), nav]);

  const toggleImmersive = () => {
    if (!cur) {
      toast('请先选择一首歌曲播放');
      return;
    }
    setShowImmersive((prev) => !prev);
  };

  const showWinControls = appMeta?.windowMode !== 'browser';
  const hideGlobalPlayerBar = nav === 'fm';
  const immersiveActive = Boolean(showImmersive && cur && !hideGlobalPlayerBar);

  return (
    <div class={`shell ${hideGlobalPlayerBar ? 'fm-exclusive' : ''} ${immersiveActive ? 'immersive-open' : ''}`}>
      {showWinControls && !isMaximized && (
        <>
          <div class="resize-handle resize-top" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'top'); }} />
          <div class="resize-handle resize-bottom" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'bottom'); }} />
          <div class="resize-handle resize-left" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'left'); }} />
          <div class="resize-handle resize-right" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'right'); }} />
          <div class="resize-handle resize-topleft" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'topleft'); }} />
          <div class="resize-handle resize-topright" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'topright'); }} />
          <div class="resize-handle resize-bottomleft" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'bottomleft'); }} />
          <div class="resize-handle resize-bottomright" onMouseDown={(e) => { if (e.button === 0) triggerWindowAction('resize', 'bottomright'); }} />
        </>
      )}

      {/* Top Bar (Frameless Drag Region + Integrated Window Controls) */}
      <header class={`topbar ${immersiveActive ? 'topbar-immersive' : ''}`} onMouseDown={handleTopbarMouseDown as any}>
        {immersiveActive ? (
          <>
            <div class="immersive-top-left">
              <button class="immersive-back-btn" title="收起沉浸歌词页 (Esc)" onClick={() => setShowImmersive(false)}>
                <Icon name="chevron-down" size={16} />
                <span>收起</span>
              </button>
            </div>
            <div class="immersive-top-tabs">
              <button
                class={`immersive-seg-btn ${immersiveTab === 'lyrics' ? 'active' : ''}`}
                onClick={() => setImmersiveTab('lyrics')}
              >
                逐字歌词
              </button>
              <button
                class={`immersive-seg-btn ${immersiveTab === 'comments' ? 'active' : ''}`}
                onClick={() => setImmersiveTab('comments')}
              >
                歌曲评论
              </button>
            </div>
            <div class="topbar-right">
              <button
                class="icon-btn"
                title="浅色/深色模式"
                onClick={() => settings && saveSettings({ ...settings, themeMode: settings.themeMode === 'dark' ? 'light' : 'dark' })}
              >
                <Icon name={settings?.themeMode === 'dark' ? 'sun' : 'moon'} size={16} />
              </button>
              {showWinControls && (
                <>
                  <span class="topbar-divider" />
                  <div class="win-controls">
                    <button class="win-ctrl-btn" title="最小化" onClick={() => triggerWindowAction('minimize')}>
                      <Icon name="win-min" size={14} />
                    </button>
                    <button class="win-ctrl-btn" title={isMaximized ? '向下还原' : '最大化'} onClick={() => triggerWindowAction('maximize')}>
                      <Icon name={isMaximized ? 'win-restore' : 'win-max'} size={13} />
                    </button>
                    <button class="win-ctrl-btn win-ctrl-close" title="关闭" onClick={() => triggerWindowAction('close')}>
                      <Icon name="win-close" size={14} />
                    </button>
                  </div>
                </>
              )}
            </div>
          </>
        ) : (
          <>
            <div class="brand" onClick={() => navigateTo('discover')}>
              <div class="brand-mark">
                <svg width="23" height="23" viewBox="12 12 76 76" fill="none" aria-hidden="true">
                  <path
                    d="M 80.4 40.1 A 32 32 0 1 1 67.0 22.9"
                    stroke="#ffffff"
                    stroke-width="9.5"
                    stroke-linecap="round"
                  />
                  <ellipse cx="44" cy="63" rx="11" ry="8.6" transform="rotate(-22 44 63)" fill="#ffffff" />
                  <path
                    d="M 51 60.5 L 51 28.5 L 65.5 35.8"
                    stroke="#ffffff"
                    stroke-width="9"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                  />
                </svg>
              </div>
              <span class="brand-name">易格音乐</span>
            </div>

            <div class="search-wrap">
              <Icon name="search" size={15} />
              <input
                class="search-input"
                style={{ marginLeft: 7 }}
                placeholder="搜索音乐、MV、歌手..."
                value={searchInput}
                onFocus={() => {
                  if (blurTimerRef.current) { clearTimeout(blurTimerRef.current); blurTimerRef.current = null; }
                  setSearchOpen(true);
                }}
                onBlur={() => {
                  if (blurTimerRef.current) clearTimeout(blurTimerRef.current);
                  blurTimerRef.current = setTimeout(() => { blurTimerRef.current = null; setSearchOpen(false); }, 180);
                }}
                onInput={(e) => setSearchInput(e.currentTarget.value)}
                onKeyDown={(e) => { if (e.key === 'Enter') doSearch(searchInput); }}
              />
              {searchInput && (
                <button
                  class="search-clear-btn"
                  title="清空搜索"
                  onMouseDown={(e) => { e.preventDefault(); setSearchInput(''); }}
                >
                  <Icon name="x" size={12} />
                </button>
              )}
              <button
                class="source-pill"
                title="切换搜索音源"
                onClick={() => {
                  const next = searchSource === 'kugou' ? 'netease' : 'kugou';
                  setSearchSource(next);
                  const q = (searchKeyword || searchInput).trim();
                  if (nav === 'search' && q) doSearch(q, next, searchTab);
                }}
              >
                {searchSource === 'kugou' ? '酷狗源' : '网易云源'}
              </button>

              {searchOpen && (
                <div class="search-dropdown">
                  {searchHistory.length > 0 && (
                    <div style={{ marginBottom: 10 }}>
                      <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, color: 'var(--text-muted)', marginBottom: 6 }}>
                        <span>搜索历史</span>
                        <span style={{ cursor: 'pointer' }} onMouseDown={() => api('/api/search/history', { method: 'DELETE' }).then(() => setSearchHistory([]))}>清空</span>
                      </div>
                      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                        {searchHistory.map((h) => (
                          <button key={h} class="btn btn-sm" onMouseDown={() => doSearch(h)}>{h}</button>
                        ))}
                      </div>
                    </div>
                  )}
                  <div style={{ fontSize: 12, color: 'var(--text-muted)', marginBottom: 6 }}>热搜推荐</div>
                  <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                    {hotWords.map((w) => (
                      <button key={w} class="btn btn-sm" onMouseDown={() => doSearch(w)}>{w}</button>
                    ))}
                  </div>
                </div>
              )}
            </div>

            <div class="topbar-right">
              <button class={`icon-btn ${nav === 'identify' ? 'active' : ''}`} title="听歌识曲" onClick={() => navigateTo('identify')}>
                <Icon name="mic" size={16} />
              </button>
              <button
                class="icon-btn"
                title="切换皮肤（网易云红 / 酷狗蓝 / 易格橙）"
                onClick={() => {
                  if (!settings) return;
                  const skins = ['netease', 'kugou', 'ecells'];
                  const next = skins[(skins.indexOf(settings.skin) + 1) % skins.length];
                  saveSettings({ ...settings, skin: next });
                  toast(next === 'netease' ? '已切换：网易云经典红' : next === 'kugou' ? '已切换：酷狗清凉蓝' : '已切换：易格活力橙');
                }}
              >
                <Icon name="palette" size={16} />
              </button>
              <button
                class="icon-btn"
                title="浅色/深色模式"
                onClick={() => settings && saveSettings({ ...settings, themeMode: settings.themeMode === 'dark' ? 'light' : 'dark' })}
              >
                <Icon name={settings?.themeMode === 'dark' ? 'sun' : 'moon'} size={16} />
              </button>
              <button class={`icon-btn ${nav === 'settings' ? 'active' : ''}`} title="设置" onClick={() => navigateTo('settings')}>
                <Icon name="settings" size={16} />
              </button>
              <div
                class={`account-chip ${nav === 'profile' ? 'active' : ''}`}
                title={auth.loggedIn ? '进入用户中心' : '登录账号'}
                onClick={() => (auth.loggedIn ? navigateTo('profile') : setShowLogin(true))}
              >
                {userProfile?.pic ? (
                  <img class="avatar-sm" src={coverProxyUrl(userProfile.pic)} />
                ) : (
                  <span class="avatar-sm">{auth.loggedIn ? 'V' : '登'}</span>
                )}
                <span>{auth.loggedIn ? (userProfile?.nickname || auth.session?.userid) : '未登录'}</span>
              </div>

              {showWinControls && (
                <>
                  <span class="topbar-divider" />
                  <div class="win-controls">
                    <button class="win-ctrl-btn" title="最小化" onClick={() => triggerWindowAction('minimize')}>
                      <Icon name="win-min" size={14} />
                    </button>
                    <button class="win-ctrl-btn" title={isMaximized ? '向下还原' : '最大化'} onClick={() => triggerWindowAction('maximize')}>
                      <Icon name={isMaximized ? 'win-restore' : 'win-max'} size={13} />
                    </button>
                    <button class="win-ctrl-btn win-ctrl-close" title="关闭" onClick={() => triggerWindowAction('close')}>
                      <Icon name="win-close" size={14} />
                    </button>
                  </div>
                </>
              )}
            </div>
          </>
        )}
      </header>

      {/* Left Sidebar */}
      <aside class="sidebar">
        <div>
          <div class="side-group-title">在线音乐</div>
          <div class={`side-item ${nav === 'discover' ? 'active' : ''}`} onClick={() => navigateTo('discover')}>
            <span class="side-nav-icon"><Icon name="home" size={16} /></span>
            <span class="side-item-label">发现音乐</span>
          </div>
          <div class={`side-item ${nav === 'fm' ? 'active' : ''}`} onClick={openPersonalFM}>
            <span class="side-nav-icon"><Icon name="radio" size={16} /></span>
            <span class="side-item-label">私人 FM</span>
          </div>
          <div class={`side-item ${nav === 'rank' ? 'active' : ''}`} onClick={() => navigateTo('rank')}>
            <span class="side-nav-icon"><Icon name="rank" size={16} /></span>
            <span class="side-item-label">排行榜</span>
          </div>
          <div class={`side-item ${nav === 'radio' ? 'active' : ''}`} onClick={() => navigateTo('radio')}>
            <span class="side-nav-icon"><Icon name="headphones" size={16} /></span>
            <span class="side-item-label">精选电台</span>
          </div>
          <div class={`side-item ${nav === 'mv' ? 'active' : ''}`} onClick={() => navigateTo('mv')}>
            <span class="side-nav-icon"><Icon name="mv" size={16} /></span>
            <span class="side-item-label">MV 精选</span>
          </div>
        </div>

        <div>
          <div class="side-group-title">我的音乐</div>
          <div class={`side-item ${nav === 'favorites' ? 'active' : ''}`} onClick={() => navigateTo('favorites')}>
            <span class="side-nav-icon"><Icon name="heart" size={16} /></span>
            <span class="side-item-label">我喜欢的音乐</span>
            <span class="badge tabular">{likedBadgeCount}</span>
          </div>
          <div class={`side-item ${nav === 'local' ? 'active' : ''}`} onClick={() => navigateTo('local')}>
            <span class="side-nav-icon"><Icon name="folder" size={16} /></span>
            <span class="side-item-label">本地音乐</span>
          </div>
          <div class={`side-item ${nav === 'downloads' ? 'active' : ''}`} onClick={() => navigateTo('downloads')}>
            <span class="side-nav-icon"><Icon name="download" size={16} /></span>
            <span class="side-item-label">下载管理</span>
          </div>
          <div class={`side-item ${nav === 'history' ? 'active' : ''}`} onClick={() => navigateTo('history')}>
            <span class="side-nav-icon"><Icon name="clock" size={16} /></span>
            <span class="side-item-label">最近播放与统计</span>
          </div>
          <div class={`side-item ${nav === 'cloud' ? 'active' : ''}`} onClick={() => navigateTo('cloud')}>
            <span class="side-nav-icon"><Icon name="cloud" size={16} /></span>
            <span class="side-item-label">酷狗云盘</span>
          </div>
          <div class={`side-item ${nav === 'webdav' ? 'active' : ''}`} onClick={() => navigateTo('webdav')}>
            <span class="side-nav-icon"><Icon name="server" size={16} /></span>
            <span class="side-item-label">WebDAV 私有云</span>
          </div>
        </div>

        <div>
          <div class="side-group-title">
            <span>我的歌单</span>
            <span style={{ cursor: 'pointer', color: 'var(--accent)' }} onClick={() => setShowImport(true)}>导入</span>
          </div>
          {userPlaylists
            .filter((pl: any) => !isLikedPlaylistObj(pl) && Number(pl?.is_def) !== 1 && String(pl?.name || '').trim() !== '默认收藏')
            .map((pl: any) => {
            const plId = String(pl.global_collection_id || pl.listid || '');
            const plPic = pl.pic || pl.imgurl || pl.flexible_cover || pl.cover || '';
            const isActive = nav === 'playlist' && activePlaylist?.id === plId;
            return (
              <div
                key={plId || pl.name}
                class={`side-item ${isActive ? 'active' : ''}`}
                title={pl.name}
                onClick={() => openKuGouPlaylist(plId, pl.name, plPic)}
              >
                <PlaylistThumb pic={plPic} name={pl.name} />
                <span class="side-item-label">{pl.name}</span>
              </div>
            );
          })}
        </div>
      </aside>

      {/* Main Content */}
      <main class="main">
        {nav === 'discover' && (
          <div>
            <div class="tabs">
              <button class={`tab-btn ${discoverTab === 'rec' ? 'active' : ''}`} onClick={() => setDiscoverTab('rec')}>个性推荐</button>
              <button class={`tab-btn ${discoverTab === 'playlists' ? 'active' : ''}`} onClick={() => setDiscoverTab('playlists')}>推荐歌单</button>
              <button class={`tab-btn ${discoverTab === 'newsongs' ? 'active' : ''}`} onClick={() => setDiscoverTab('newsongs')}>新歌速递</button>
            </div>

            {discoverTab === 'rec' && (
              <>
                <div class="page-header" style={{ marginBottom: 10 }}>
                  <div style={{ fontSize: 16, fontWeight: 700 }}>推荐歌单</div>
                </div>
                <div class="card-grid">
                  {recPlaylists.slice(0, 10).map((pl: any, idx: number) => (
                    <div key={idx} class="media-card" onClick={() => openKuGouPlaylist(pl.global_collection_id || pl.specialid, pl.specialname || pl.name, pl.imgurl || pl.flexible_cover)}>
                      <div class="cover-box">
                        <img src={coverProxyUrl(pl.flexible_cover || pl.imgurl || pl.pic)} />
                        <div class="cover-play-fab"><Icon name="play" size={14} /></div>
                      </div>
                      <div class="card-title">{pl.specialname || pl.name}</div>
                    </div>
                  ))}
                </div>

                <div class="page-header" style={{ marginBottom: 10 }}>
                  <div style={{ fontSize: 16, fontWeight: 700 }}>{dailySongs.length > 0 ? '每日推荐歌曲' : '热门新歌速递'}</div>
                </div>
                <SongTable
                  songs={dailySongs.length > 0 ? dailySongs : newSongs}
                  currentHash={cur?.hash}
                  favoriteHashes={favSet}
                  onPlayList={playList}
                  onEnqueueNext={(t) => api('/api/player/queue/next', { method: 'POST', body: JSON.stringify(t) }).then(() => toast('已添加到下一首播放'))}
                  onToggleFavorite={toggleFav}
                  onDownload={startDownload}
                  onOpenMV={openMVForSong}
                />
              </>
            )}

            {discoverTab === 'playlists' && (
              <div class="card-grid">
                {recPlaylists.map((pl: any, idx: number) => (
                  <div key={idx} class="media-card" onClick={() => openKuGouPlaylist(pl.global_collection_id || pl.specialid, pl.specialname || pl.name, pl.imgurl || pl.flexible_cover)}>
                    <div class="cover-box">
                      <img src={coverProxyUrl(pl.flexible_cover || pl.imgurl || pl.pic)} />
                      <div class="cover-play-fab"><Icon name="play" size={14} /></div>
                    </div>
                    <div class="card-title">{pl.specialname || pl.name}</div>
                  </div>
                ))}
              </div>
            )}

            {discoverTab === 'newsongs' && (
              <SongTable songs={newSongs} currentHash={cur?.hash} favoriteHashes={favSet} onPlayList={playList} onEnqueueNext={(t) => api('/api/player/queue/next', { method: 'POST', body: JSON.stringify(t) })} onToggleFavorite={toggleFav} onDownload={startDownload} onOpenMV={openMVForSong} />
            )}
          </div>
        )}

        {nav === 'rank' && (
          <div>
            <div class="page-title" style={{ marginBottom: 16 }}>官方排行榜</div>
            <div class="card-grid">
              {ranks.map((r: any) => (
                <div key={r.rankid} class="media-card" onClick={() => openRank(r)}>
                  <div class="cover-box">
                    <img src={coverProxyUrl(r.imgurl || r.banner7url)} />
                    <div class="cover-play-fab"><Icon name="play" size={14} /></div>
                  </div>
                  <div class="card-title">{r.rankname}</div>
                  <div class="card-sub">{r.update_frequency || '每日更新'}</div>
                </div>
              ))}
            </div>
          </div>
        )}

        {nav === 'radio' && (
          <div>
            <div class="page-title" style={{ marginBottom: 16 }}>精选音乐电台</div>
            <div class="card-grid">
              {fmRadios.map((fm: any, idx: number) => (
                <div key={fm.fmid || idx} class="media-card" onClick={async () => {
                  try {
                    const res = await api(`/api/kg/fm/songs?fmid=${fm.fmid || fm.id}&type=${fm.fmtype || 2}&size=30`);
                    const songsRaw = Array.isArray(res) ? res[0]?.songs : (res?.data?.[0]?.songs || res?.songs || res);
                    const list = extractSongArray(songsRaw);
                    if (list.length) playList(list, 0);
                    else toast('该电台暂未拉取到曲目');
                  } catch (e: any) { toast(e.message); }
                }}>
                  <div class="cover-box">
                    <img src={coverProxyUrl(fm.imgurl || fm.imgUrl100 || fm.banner)} alt="" />
                    <div class="cover-play-fab"><Icon name="play" size={14} /></div>
                  </div>
                  <div class="card-title">{fm.fmname || fm.name}</div>
                  {fm.description && <div class="card-sub">{fm.description}</div>}
                </div>
              ))}
            </div>
          </div>
        )}

        {nav === 'mv' && (
          <div>
            <div class="page-header">
              <div class="page-title">MV 精选</div>
              <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                {['华语', '热门MV', '欧美', '日韩', '现场Live'].map((cat) => (
                  <button
                    key={cat}
                    class={`btn btn-sm ${mvCategory === cat ? 'btn-primary' : ''}`}
                    onClick={() => loadMvCategory(cat)}
                  >
                    {cat}
                  </button>
                ))}
              </div>
            </div>
            <div class="card-grid" style={{ gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))' }}>
              {(() => {
                const normalizedMVs = extractKuGouMVArray(mvList);
                return normalizedMVs.map((m, idx) => (
                  <div key={`${m.mvHash}_${idx}`} class="media-card" onClick={() => openMVQueue(normalizedMVs, idx)}>
                    <div class="cover-box wide">
                      <img src={coverProxyUrl(m.coverUrl)} alt="" loading="lazy" />
                      {m.durationMs > 0 && <span class="mv-badge-duration tabular">{formatTime(m.durationMs)}</span>}
                      <div class="cover-play-fab"><Icon name="play" size={14} /></div>
                    </div>
                    <div class="card-title">{m.title}</div>
                    <div class="card-sub">{m.artist}</div>
                  </div>
                ));
              })()}
            </div>
          </div>
        )}

        {nav === 'search' && (() => {
          const activeKw = (searchKeyword || searchInput).trim();
          const selectedSongs = searchResults.filter((s, i) => selectedSongKeys.has(getSongSelectKey(s, i)));
          const selectedMVs = searchMVs.filter((m, i) => selectedMvKeys.has(`${m.mvHash}_${i}`));
          const allMvsSelected = searchMVs.length > 0 && searchMVs.every((m, i) => selectedMvKeys.has(`${m.mvHash}_${i}`));

          const toggleSongSelect = (key: string) => {
            setSelectedSongKeys((prev) => {
              const next = new Set(prev);
              if (next.has(key)) next.delete(key);
              else next.add(key);
              return next;
            });
          };
          const toggleAllSongs = () => {
            const allKeys = searchResults.map((s, i) => getSongSelectKey(s, i));
            const allChecked = allKeys.length > 0 && allKeys.every((k) => selectedSongKeys.has(k));
            setSelectedSongKeys(allChecked ? new Set() : new Set(allKeys));
          };
          const toggleMvSelect = (key: string) => {
            setSelectedMvKeys((prev) => {
              const next = new Set(prev);
              if (next.has(key)) next.delete(key);
              else next.add(key);
              return next;
            });
          };
          const toggleAllMvs = () => {
            const allKeys = searchMVs.map((m, i) => `${m.mvHash}_${i}`);
            setSelectedMvKeys(allMvsSelected ? new Set() : new Set(allKeys));
          };

          return (
            <div>
              <div class="page-header" style={{ marginBottom: 12 }}>
                <div class="page-title">搜索「{activeKw}」</div>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button
                    class={`btn btn-sm ${searchSource === 'kugou' ? 'btn-primary' : ''}`}
                    onClick={() => { setSearchSource('kugou'); if (activeKw) doSearch(activeKw, 'kugou', searchTab); }}
                  >酷狗音源</button>
                  <button
                    class={`btn btn-sm ${searchSource === 'netease' ? 'btn-primary' : ''}`}
                    onClick={() => { setSearchSource('netease'); if (activeKw) doSearch(activeKw, 'netease', searchTab); }}
                  >网易云音源</button>
                </div>
              </div>

              <div class="tabs" style={{ marginBottom: 14 }}>
                <button
                  class={`tab-btn ${searchTab === 'song' ? 'active' : ''}`}
                  onClick={() => switchSearchTab('song')}
                >
                  单曲{searchResults.length > 0 ? ` (${searchResults.length})` : ''}
                </button>
                <button
                  class={`tab-btn ${searchTab === 'mv' ? 'active' : ''}`}
                  onClick={() => switchSearchTab('mv')}
                >
                  MV{searchMVs.length > 0 ? ` (${searchMVs.length})` : ''}
                </button>
              </div>

              {searchTab === 'song' && (
                <>
                  <div class={`search-toolbar ${searchBatchMode ? 'batch-active' : ''}`}>
                    {!searchBatchMode ? (
                      <>
                        <button
                          class="btn btn-primary btn-sm"
                          disabled={!searchResults.length}
                          onClick={() => searchResults.length && playList(searchResults, 0)}
                        >
                          <Icon name="play" size={12} /> 播放全部
                        </button>
                        <button
                          class="btn btn-sm"
                          disabled={!searchResults.length}
                          onClick={() => appendTracksToQueue(searchResults)}
                        >
                          <Icon name="plus" size={13} /> 全部加入队列
                        </button>
                        <button
                          class="btn btn-sm"
                          disabled={!searchResults.length}
                          onClick={() => { setSearchBatchMode(true); setSelectedSongKeys(new Set()); }}
                        >
                          批量操作
                        </button>
                      </>
                    ) : (
                      <>
                        <span class="tabular" style={{ fontSize: 12.5, fontWeight: 600, color: 'var(--accent)', marginRight: 4 }}>
                          已选 {selectedSongs.length} 首
                        </span>
                        <button
                          class="btn btn-primary btn-sm"
                          disabled={!selectedSongs.length}
                          onClick={() => {
                            if (!selectedSongs.length) return;
                            playList(selectedSongs, 0);
                            toast(`开始播放选中的 ${selectedSongs.length} 首歌曲`);
                          }}
                        >
                          <Icon name="play" size={12} /> 播放选中
                        </button>
                        <button
                          class="btn btn-sm"
                          disabled={!selectedSongs.length}
                          onClick={() => appendTracksToQueue(selectedSongs)}
                        >
                          <Icon name="plus" size={13} /> 加入队列
                        </button>
                        <button
                          class="btn btn-sm"
                          disabled={!selectedSongs.length}
                          onClick={() => {
                            selectedSongs.forEach((s) => startDownload(s));
                            toast(`已提交 ${selectedSongs.length} 首歌曲的下载任务`);
                          }}
                        >
                          <Icon name="download" size={13} /> 批量下载
                        </button>
                        <button
                          class="btn btn-sm"
                          style={{ marginLeft: 'auto' }}
                          onClick={() => { setSearchBatchMode(false); setSelectedSongKeys(new Set()); }}
                        >
                          完成
                        </button>
                      </>
                    )}
                  </div>

                  <SongTable
                    songs={searchResults}
                    currentHash={cur?.hash}
                    favoriteHashes={favSet}
                    onPlayList={playList}
                    onEnqueueNext={(t) => api('/api/player/queue/next', { method: 'POST', body: JSON.stringify(t) })}
                    onToggleFavorite={toggleFav}
                    onDownload={startDownload}
                    onOpenMV={openMVForSong}
                    selectable={searchBatchMode}
                    selectedKeys={selectedSongKeys}
                    onToggleSelect={toggleSongSelect}
                    onToggleSelectAll={toggleAllSongs}
                    emptyText={searchLoading ? '正在搜索单曲...' : '暂无相关歌曲'}
                  />

                  {searchSongHasMore && !searchLoading && (
                    <div style={{ textAlign: 'center', marginTop: 16 }}>
                      <button class="btn btn-sm" onClick={() => fetchSearchSongs(activeKw, searchSource, searchSongPage + 1, true)}>
                        加载更多单曲
                      </button>
                    </div>
                  )}
                  {searchLoading && searchResults.length > 0 && (
                    <div style={{ textAlign: 'center', padding: 14, color: 'var(--text-muted)', fontSize: 12.5 }}>正在加载更多...</div>
                  )}
                </>
              )}

              {searchTab === 'mv' && (
                <>
                  <div class={`search-toolbar ${searchBatchMode ? 'batch-active' : ''}`}>
                    {!searchBatchMode ? (
                      <>
                        <button
                          class="btn btn-primary btn-sm"
                          disabled={!searchMVs.length}
                          onClick={() => searchMVs.length && openMVQueue(searchMVs, 0)}
                        >
                          <Icon name="play" size={12} /> 播放全部 MV
                        </button>
                        <button
                          class="btn btn-sm"
                          disabled={!searchMVs.length}
                          onClick={() => { setSearchBatchMode(true); setSelectedMvKeys(new Set()); }}
                        >
                          批量选择
                        </button>
                      </>
                    ) : (
                      <>
                        <button class="btn btn-sm" onClick={toggleAllMvs}>
                          {allMvsSelected ? '取消全选' : '全选'}
                        </button>
                        <span class="tabular" style={{ fontSize: 12.5, fontWeight: 600, color: 'var(--accent)', margin: '0 4px' }}>
                          已选 {selectedMVs.length} 个 MV
                        </span>
                        <button
                          class="btn btn-primary btn-sm"
                          disabled={!selectedMVs.length}
                          onClick={() => {
                            if (!selectedMVs.length) return;
                            openMVQueue(selectedMVs, 0);
                          }}
                        >
                          <Icon name="play" size={12} /> 批量播放选中
                        </button>
                        <button
                          class="btn btn-sm"
                          style={{ marginLeft: 'auto' }}
                          onClick={() => { setSearchBatchMode(false); setSelectedMvKeys(new Set()); }}
                        >
                          完成
                        </button>
                      </>
                    )}
                  </div>

                  {!searchMVs.length ? (
                    <div style={{ padding: '48px 0', textAlign: 'center', color: 'var(--text-muted)' }}>
                      {searchMvLoading ? '正在搜索 MV...' : '暂无相关 MV'}
                    </div>
                  ) : (
                    <div class="card-grid" style={{ gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))' }}>
                      {searchMVs.map((m, idx) => {
                        const selKey = `${m.mvHash}_${idx}`;
                        const isSelected = searchBatchMode && selectedMvKeys.has(selKey);
                        const pcLabel = formatPlayCount(m.playCount);
                        return (
                          <div
                            key={selKey}
                            class={`media-card ${isSelected ? 'selected' : ''}`}
                            onClick={() => {
                              if (searchBatchMode) {
                                toggleMvSelect(selKey);
                              } else {
                                openMVQueue(searchMVs, idx);
                              }
                            }}
                          >
                            <div class="cover-box wide">
                              <img src={coverProxyUrl(m.coverUrl)} alt="" loading="lazy" />
                              {searchBatchMode && (
                                <label class="mv-card-check" onClick={(e) => e.stopPropagation()}>
                                  <input
                                    type="checkbox"
                                    class="batch-checkbox"
                                    checked={isSelected}
                                    onChange={() => toggleMvSelect(selKey)}
                                  />
                                </label>
                              )}
                              {m.durationMs > 0 && <span class="mv-badge-duration tabular">{formatTime(m.durationMs)}</span>}
                              <span class="mv-badge-source">
                                {m.source === 'netease' ? '网易云' : '酷狗'}{pcLabel ? ` · ${pcLabel}` : ''}
                              </span>
                              {!searchBatchMode && (
                                <div class="cover-play-fab"><Icon name="play" size={14} /></div>
                              )}
                            </div>
                            <div class="card-title" title={m.title}>{m.title}</div>
                            <div class="card-sub">{m.artist || '未知歌手'}</div>
                          </div>
                        );
                      })}
                    </div>
                  )}

                  {searchMvHasMore && !searchMvLoading && (
                    <div style={{ textAlign: 'center', marginTop: 8 }}>
                      <button class="btn btn-sm" onClick={() => fetchSearchMVs(activeKw, searchSource, searchMvPage + 1, true)}>
                        加载更多 MV
                      </button>
                    </div>
                  )}
                  {searchMvLoading && searchMVs.length > 0 && (
                    <div style={{ textAlign: 'center', padding: 14, color: 'var(--text-muted)', fontSize: 12.5 }}>正在加载更多 MV...</div>
                  )}
                </>
              )}
            </div>
          );
        })()}

        {nav === 'playlist' && activePlaylist && (
          <div>
            <div style={{ display: 'flex', gap: 18, alignItems: 'center', marginBottom: 18 }}>
              {activePlaylist.cover && <img src={coverProxyUrl(activePlaylist.cover)} style={{ width: 120, height: 120, borderRadius: 12, objectFit: 'cover', border: '1px solid var(--border)' }} />}
              <div>
                <div class="page-title">{activePlaylist.title}</div>
                <div class="tabular" style={{ color: 'var(--text-muted)', marginTop: 6, fontSize: 13 }}>
                  共 {activePlaylist.songs.length} 首歌曲{activePlaylist.loading ? '（正在加载全部...）' : ''}
                </div>
                <button class="btn btn-primary" style={{ marginTop: 12 }} onClick={() => activePlaylist.songs.length && playList(activePlaylist.songs, 0)}>▶ 播放全部</button>
              </div>
            </div>
            <SongTable songs={activePlaylist.songs} currentHash={cur?.hash} favoriteHashes={favSet} onPlayList={playList} onEnqueueNext={(t) => api('/api/player/queue/next', { method: 'POST', body: JSON.stringify(t) })} onToggleFavorite={toggleFav} onDownload={startDownload} onOpenMV={openMVForSong} />
          </div>
        )}

        {nav === 'favorites' && (
          <div>
            <div class="page-header">
              <div class="page-title">我喜欢的音乐 <span class="tabular" style={{ fontSize: 13, color: 'var(--text-muted)' }}>({favorites.length} 首)</span></div>
              <div style={{ display: 'flex', gap: 8 }}>
                {likedPlaylist && (
                  <button class="btn" disabled={loadingFavorites} onClick={() => loadLikedPlaylistSongs(likedPlaylist)}>
                    {loadingFavorites ? '同步中...' : '刷新云端'}
                  </button>
                )}
                {favorites.length > 0 && <button class="btn btn-primary" onClick={() => playList(favorites, 0)}>▶ 播放全部</button>}
              </div>
            </div>
            <SongTable
              songs={favorites}
              currentHash={cur?.hash}
              favoriteHashes={favSet}
              onPlayList={playList}
              onEnqueueNext={(t) => api('/api/player/queue/next', { method: 'POST', body: JSON.stringify(t) })}
              onToggleFavorite={toggleFav}
              onDownload={startDownload}
              onOpenMV={openMVForSong}
              emptyText={loadingFavorites ? '正在同步「我喜欢」歌单...' : '还没有喜欢的歌曲，点击小红心即可收藏'}
            />
          </div>
        )}

        {nav === 'fm' && (
          <PersonalFMView
            mode={fmMode}
            songs={personalFmSongs}
            activeTrack={fmDisplayTrack}
            nextTrack={fmNextTrack}
            history={fmHistory}
            loading={loadingPersonalFm}
            fmActive={fmActive}
            player={player}
            lyrics={lyrics}
            lyricsLoading={lyricsLoading}
            lyricOffsetMs={settings?.lyricOffsetMs || 0}
            favSet={favSet}
            onChangeMode={handleFmChangeMode}
            onTogglePlay={handleFmTogglePlay}
            onNextTrack={handleFmNext}
            onTuneRandom={handleFmTuneRandom}
            onDislike={handleFmDislikeCurrent}
            onToggleFavorite={toggleFav}
            onDownload={startDownload}
            onOpenMV={openMVForSong}
            onReplayHistory={handleFmReplayHistory}
            onSeek={commitSeek}
            seekLockUntilRef={seekLockUntilRef}
            desktopLyricsEnabled={Boolean(settings?.desktopLyrics.enabled)}
            onToggleDesktopLyrics={() => settings && saveSettings({ ...settings, desktopLyrics: { ...settings.desktopLyrics, enabled: !settings.desktopLyrics.enabled } })}
            onChangeQuality={(q) => api('/api/player/quality', { method: 'POST', body: JSON.stringify({ quality: q }) }).then(setPlayer).catch((e) => toast(e.message))}
            onOpenEffects={() => setShowEffects(true)}
            onToggleMute={() => {
              if (!player) return;
              api('/api/player/effects', { method: 'POST', body: JSON.stringify({ ...player.effects, muted: !player.effects.muted }) }).then(setPlayer).catch((e) => toast(e.message));
            }}
            onChangeVolume={(v) => {
              if (!player) return;
              api('/api/player/effects', { method: 'POST', body: JSON.stringify({ ...player.effects, muted: false, volume: v / 100 }) })
                .then(setPlayer)
                .catch((err) => toast(err.message));
            }}
          />
        )}

        {nav === 'cloud' && (
          <div>
            <div class="page-title" style={{ marginBottom: 14 }}>酷狗音乐云盘</div>
            <SongTable songs={cloudSongs} currentHash={cur?.hash || cur?.id} favoriteHashes={favSet} onPlayList={playList} onEnqueueNext={enqueueNext} onToggleFavorite={toggleFav} onDownload={startDownload} emptyText="请先登录酷狗账号查看个人云盘" />
          </div>
        )}

        {nav === 'local' && <LocalMusicView currentHash={cur?.hash || cur?.id} favSet={favSet} onPlayList={playList} onEnqueueNext={enqueueNext} onToggleFav={toggleFav} onDownload={startDownload} toast={toast} />}
        {nav === 'downloads' && (
          <DownloadsView
            currentHash={cur?.hash || cur?.id}
            favSet={favSet}
            downloadQuality={settings?.downloadQuality || 'high'}
            onChangeDownloadQuality={(q: string) => settings && saveSettings({ ...settings, downloadQuality: q })}
            onPlayList={playList}
            onEnqueueNext={enqueueNext}
            onToggleFav={toggleFav}
            toast={toast}
          />
        )}
        {nav === 'webdav' && <WebDAVView currentHash={cur?.hash || cur?.id} favSet={favSet} onPlayList={playList} onEnqueueNext={enqueueNext} onToggleFav={toggleFav} onDownload={startDownload} toast={toast} />}
        {nav === 'history' && <HistoryStatsView currentHash={cur?.hash || cur?.id} favSet={favSet} onPlayList={playList} onEnqueueNext={enqueueNext} onToggleFav={toggleFav} onDownload={startDownload} />}
        {nav === 'identify' && <IdentifyView onPlayTrack={playSingle} toast={toast} />}
        {nav === 'mvplayer' && (mvQueue.length > 0 ? (
          <MVPlayerView
            queue={mvQueue}
            index={mvIndex}
            urls={mvPlayUrls}
            qualities={mvQualities}
            selectedQuality={mvSelectedQuality}
            loading={mvPlayLoading}
            error={mvPlayError}
            audioPlaying={Boolean(player?.playing || player?.buffering)}
            immersiveOpen={showImmersive}
            onVideoPlay={pauseAudioIfActive}
            onSelectIndex={(idx) => playMVAtIndex(mvQueue, idx, 0)}
            onSelectQuality={(qKey) => playMVAtIndex(mvQueue, mvIndex, 0, qKey)}
            onAllUrlsFailed={() => {
              if (mvIndex + 1 < mvQueue.length) {
                toast(`「${mvQueue[mvIndex]?.title || '当前 MV'}」播放失败，已自动切换下一个`);
                playMVAtIndex(mvQueue, mvIndex + 1, 1);
              } else {
                setMvPlayError('视频流加载失败，请尝试切换清晰度或音源');
              }
            }}
            onRemoveIndex={(idx) => {
              const next = mvQueue.filter((_, i) => i !== idx);
              if (next.length === 0) {
                setMvQueue([]);
                navigateTo(prevNavRef.current || 'mv');
                return;
              }
              setMvQueue(next);
              if (idx < mvIndex) {
                setMvIndex(mvIndex - 1);
              } else if (idx === mvIndex) {
                const nextIdx = Math.min(idx, next.length - 1);
                playMVAtIndex(next, nextIdx, 0);
              }
            }}
            onBack={() => navigateTo(prevNavRef.current || 'mv')}
          />
        ) : (
          <div style={{ padding: '64px 0', textAlign: 'center', color: 'var(--text-muted)' }}>
            <div>暂无待播放的 MV</div>
            <button class="btn btn-primary btn-sm" style={{ marginTop: 14 }} onClick={() => navigateTo(prevNavRef.current || 'mv')}>
              返回 MV 精选
            </button>
          </div>
        ))}
        {nav === 'profile' && auth.loggedIn && (
          <UserCenterView
            auth={auth}
            userProfile={userProfile}
            userVip={userVip}
            vipRecord={vipRecord}
            settings={settings}
            playlistCount={userPlaylists.filter((pl: any) => !isLikedPlaylistObj(pl) && Number(pl?.is_def) !== 1 && String(pl?.name || '').trim() !== '默认收藏').length}
            favoriteCount={likedBadgeCount}
            refreshing={profileRefreshing}
            claimingVip={claimingVip}
            onRefresh={handleRefreshProfile}
            onClaimVip={handleClaimVip}
            onToggleAutoClaim={(enabled) => settings && saveSettings({ ...settings, autoClaimVip: enabled })}
            onOpenLoginModal={() => setShowLogin(true)}
            onSwitchAccount={handleSwitchAccount}
            onRemoveAccount={handleRemoveAccount}
            onLogout={handleLogout}
            toast={toast}
          />
        )}
        {nav === 'settings' && settings && <SettingsView settings={settings} appMeta={appMeta} onSave={saveSettings} toast={toast} />}
      </main>

      {/* Bottom Player Bar (Hidden in Exclusive FM Radio Mode) */}
      {!hideGlobalPlayerBar && (
      <footer class="playerbar">
        <div class="pb-left">
          <div
            class={`pb-left-trigger ${cur ? 'clickable' : ''}`}
            onClick={toggleImmersive}
            title={cur ? (showImmersive ? '收起沉浸歌词页' : '展开沉浸歌词页') : '选择一首歌开始聆听'}
          >
            <div class="pb-cover-wrap">
              {hasCurCover && !pbCoverFailed ? (
                <img
                  class="pb-cover"
                  alt=""
                  src={coverProxyUrl(cur!.coverUrl, cur!.localPath)}
                  onError={() => setPbCoverFailed(true)}
                />
              ) : (
                <div class="pb-cover pb-cover-placeholder">
                  <Icon name="music" size={20} />
                </div>
              )}
              {cur && (
                <span class="pb-cover-mask" aria-hidden="true">
                  <Icon name={showImmersive ? 'chevron-down' : 'chevron-up'} size={18} />
                </span>
              )}
            </div>
            <div class="pb-meta">
              <div class="pb-title">{cur?.title || '易格音乐'}</div>
              <div class="pb-artist">{player?.lastError || (player?.buffering ? '正在缓冲加载...' : cur?.artist) || '选择一首歌开始聆听'}</div>
            </div>
          </div>
          {cur && (
            <button class="icon-btn" onClick={() => toggleFav(cur)}>
              <Icon name={isTrackLiked(cur, favSet) ? 'heart-fill' : 'heart'} size={15} />
            </button>
          )}
        </div>

        <div class="pb-center">
          <div class="pb-controls">
            <button class="icon-btn" title="切换播放模式" onClick={cycleMode} style={{ fontSize: 11, fontWeight: 700, width: 'auto', padding: '0 6px' }}>
              {player?.mode === 'shuffle' ? '随机' : player?.mode === 'repeat_one' ? '单曲' : '顺序'}
            </button>
            <button class="icon-btn" onClick={() => api('/api/player/prev', { method: 'POST' }).then(setPlayer).catch((e) => toast(e.message))}>
              <Icon name="prev" size={16} />
            </button>
            <button class="play-fab" onClick={() => api('/api/player/toggle', { method: 'POST' }).then(setPlayer).catch((e) => toast(e.message))}>
              <Icon name={player?.playing ? 'pause' : 'play'} size={17} />
            </button>
            <button class="icon-btn" onClick={() => api('/api/player/next', { method: 'POST' }).then(setPlayer).catch((e) => toast(e.message))}>
              <Icon name="next" size={16} />
            </button>
            <button
              class={`icon-btn ${settings?.desktopLyrics.enabled ? 'active' : ''}`}
              title="桌面悬浮歌词"
              style={{ fontSize: 12, fontWeight: 700 }}
              onClick={() => settings && saveSettings({ ...settings, desktopLyrics: { ...settings.desktopLyrics, enabled: !settings.desktopLyrics.enabled } })}
            >
              词
            </button>
          </div>
          <ProgressBar
            enabled={Boolean(cur)}
            fallbackDurationMs={player?.durationMs || 0}
            onCommitSeek={commitSeek}
            seekLockUntilRef={seekLockUntilRef}
          />
        </div>

        <div class="pb-right">
          <select
            class="source-pill"
            value={player?.quality || '320'}
            onChange={(e) => api('/api/player/quality', { method: 'POST', body: JSON.stringify({ quality: e.currentTarget.value }) }).then(setPlayer).catch((e) => toast(e.message))}
          >
            <option value="128">标准</option>
            <option value="320">高品 HQ</option>
            <option value="flac">无损 SQ</option>
          </select>
          <button class="icon-btn" title="音效与 10 段均衡器" onClick={() => setShowEffects(true)}>
            <Icon name="eq" size={16} />
          </button>
          <button
            class="icon-btn"
            title="静音/恢复"
            onClick={() => {
              if (!player) return;
              api('/api/player/effects', { method: 'POST', body: JSON.stringify({ ...player.effects, muted: !player.effects.muted }) }).then(setPlayer).catch((e) => toast(e.message));
            }}
          >
            <Icon name={player?.effects?.muted ? 'mute' : 'volume'} size={16} />
          </button>
          <input
            class="slider vol-slider"
            type="range"
            min={0}
            max={100}
            value={localVol ?? Math.round((player?.effects?.volume ?? 0.8) * 100)}
            onInput={(e) => {
              if (!player) return;
              const v = Number(e.currentTarget.value);
              setLocalVol(v);
              if (volThrottleRef.current) clearTimeout(volThrottleRef.current);
              volThrottleRef.current = setTimeout(() => {
                volThrottleRef.current = null;
                api('/api/player/effects', { method: 'POST', body: JSON.stringify({ ...player.effects, muted: false, volume: v / 100 }) })
                  .then((st) => { setPlayer(st); setLocalVol(null); })
                  .catch((err) => toast(err.message));
              }, 80);
            }}
          />
          <button class={`icon-btn ${showQueue ? 'active' : ''}`} title="播放队列" onClick={() => setShowQueue(!showQueue)}>
            <Icon name="queue" size={16} />
          </button>
        </div>
      </footer>
      )}

      {immersiveActive && player && (
        <ImmersivePlayer
          state={player}
          lyrics={lyrics}
          lyricsLoading={lyricsLoading}
          tab={immersiveTab}
          lyricOffsetMs={settings?.lyricOffsetMs || 0}
          onChangeOffset={(d) => settings && saveSettings({ ...settings, lyricOffsetMs: (settings.lyricOffsetMs || 0) + d })}
          onSeek={(ms) => commitSeek(ms)}
          onClose={() => setShowImmersive(false)}
        />
      )}

      {showQueue && player && (
        <QueueDrawer
          state={player}
          fmActive={fmActive}
          fmModeLabel={fmPlayingMode ? FM_MODE_META[fmPlayingMode].label : FM_MODE_META[fmMode].label}
          onPlayIndex={(idx) => (fmActive ? playFMList(player.queue, idx, fmPlayingMode || fmMode) : playList(player.queue, idx))}
          onRemove={(idx) => api('/api/player/queue/remove', { method: 'POST', body: JSON.stringify({ index: idx }) }).then(setPlayer).catch((e) => toast(e.message))}
          onClear={() => {
            exitFmState();
            api('/api/player/queue/clear', { method: 'POST' }).then(setPlayer).catch((e) => toast(e.message));
          }}
          onClose={() => setShowQueue(false)}
        />
      )}

      {showEffects && player && (
        <EffectsModal
          effects={player.effects}
          presets={eqPresets}
          profiles={effectProfiles}
          bandsHz={eqBandsHz}
          onSave={(next) => api('/api/player/effects', { method: 'POST', body: JSON.stringify(next) }).then(setPlayer).catch((e) => toast(e.message))}
          onClose={() => setShowEffects(false)}
        />
      )}

      {showLogin && (
        <LoginModal
          accounts={auth.accounts || []}
          currentUserId={auth.session?.userid}
          onSuccess={() => { setShowLogin(false); loadAuthAndUser(); }}
          onClose={() => setShowLogin(false)}
          toast={toast}
        />
      )}

      {showImport && (
        <ImportPlaylistModal
          onClose={() => setShowImport(false)}
          onImported={async (name, songNames) => {
            const reqId = ++playlistReqRef.current;
            setShowImport(false);
            navigateTo('playlist');
            setActivePlaylist({ title: `导入：${name}`, songs: [] });
            const found: Track[] = [];
            for (const sname of songNames.slice(0, 30)) {
              if (reqId !== playlistReqRef.current) return;
              try {
                const r = await api(`/api/kg/search?keywords=${encodeURIComponent(sname)}&type=song&page=1&pagesize=1`);
                const arr = extractSongArray(r);
                if (arr.length) found.push(arr[0]);
              } catch { /* skip */ }
            }
            if (reqId === playlistReqRef.current) {
              setActivePlaylist({ title: `导入：${name}`, songs: found });
            }
          }}
          toast={toast}
        />
      )}

      {toastMsg && <div class="toast">{toastMsg}</div>}
    </div>
  );
}
