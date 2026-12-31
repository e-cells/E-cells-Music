import { useEffect, useRef, useState } from 'preact/hooks';
import {
  AppSettings, DownloadTask, DownloadedItem, MVItem, MVQualityOption, Track,
  api, coverProxyUrl, downloadBus, formatBytes, formatQualityLabel, formatTime, mediaProxyUrl,
} from '../api/client';
import { Icon } from '../components/Icons';
import { SongTable } from '../components/SongTable';

export function LocalMusicView({
  currentHash, favSet, onPlayList, onEnqueueNext, onToggleFav, onDownload, toast,
}: any) {
  const [dirs, setDirs] = useState<string[]>([]);
  const [songs, setSongs] = useState<Track[]>([]);
  const [scanning, setScanning] = useState(false);
  const scanTimerRef = useRef<any>(null);

  const load = async () => {
    try {
      const res = await api('/api/local/list');
      setDirs(res.dirs || []);
      setSongs((res.songs || []).map((s: any) => ({
        id: s.id, hash: s.id, title: s.title, artist: s.artist || '本地音乐',
        albumName: s.album || '', albumId: '', albumAudioId: '', coverUrl: '',
        durationMs: s.durationMs || 0, source: 'local', localPath: s.path,
      })));
    } catch (e: any) {
      toast?.(e.message);
    }
  };

  useEffect(() => {
    load();
    return () => { if (scanTimerRef.current) clearTimeout(scanTimerRef.current); };
  }, []);

  const addFolder = async () => {
    try {
      const res = await api('/api/local/pick-dir');
      if (res.dir && !dirs.includes(res.dir)) {
        const next = [...dirs, res.dir];
        setDirs(next);
        setScanning(true);
        await api('/api/local/scan', { method: 'POST', body: JSON.stringify({ dirs: next }) });
        toast('已添加目录并开始扫描');
        if (scanTimerRef.current) clearTimeout(scanTimerRef.current);
        scanTimerRef.current = setTimeout(() => { load().finally(() => setScanning(false)); }, 1200);
      }
    } catch (e: any) {
      toast(e.message);
      setScanning(false);
    }
  };

  const rescan = async () => {
    setScanning(true);
    try {
      await api('/api/local/scan', { method: 'POST', body: JSON.stringify({ dirs }) });
      toast('正在重新扫描本地音乐...');
      if (scanTimerRef.current) clearTimeout(scanTimerRef.current);
      scanTimerRef.current = setTimeout(() => { load().finally(() => setScanning(false)); }, 1200);
    } catch (e: any) {
      toast(e.message);
      setScanning(false);
    }
  };

  return (
    <div>
      <div class="page-header">
        <div class="page-title">本地音乐 <span class="tabular" style={{ fontSize: 13, color: 'var(--text-muted)' }}>({songs.length} 首)</span></div>
        <div style={{ display: 'flex', gap: 8 }}>
          <button class="btn btn-primary" onClick={addFolder}>+ 添加文件夹</button>
          <button class="btn" disabled={scanning} onClick={rescan}>{scanning ? '扫描中...' : '刷新扫描'}</button>
        </div>
      </div>
      {dirs.length > 0 && (
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginBottom: 14 }}>
          {dirs.map((d) => (
            <span key={d} class="btn btn-sm" style={{ cursor: 'default' }}>{d}</span>
          ))}
        </div>
      )}
      <SongTable songs={songs} currentHash={currentHash} favoriteHashes={favSet} onPlayList={onPlayList} onEnqueueNext={onEnqueueNext} onToggleFavorite={onToggleFav} onDownload={onDownload} emptyText="点击右上角「添加文件夹」扫描电脑中的 MP3 / FLAC / M4A / WAV / OGG 歌曲" />
    </div>
  );
}

export function DownloadsView({
  currentHash, favSet, downloadQuality, onChangeDownloadQuality,
  onPlayList, onEnqueueNext, onToggleFav, toast,
}: any) {
  const [tab, setTab] = useState<'downloaded' | 'downloading'>('downloaded');
  const [data, setData] = useState<{ downloadDir: string; items: DownloadedItem[]; tasks: DownloadTask[] }>({
    downloadDir: '', items: [], tasks: [],
  });
  const [ctxMenu, setCtxMenu] = useState<{ x: number; y: number; song: Track; index: number } | null>(null);

  const load = () => api('/api/downloads/list').then((res) => {
    setData({
      downloadDir: res.downloadDir || '',
      items: res.items || [],
      tasks: res.tasks || [],
    });
  }).catch(() => {});

  useEffect(() => {
    load();
    const unsub = downloadBus.subscribe((task) => {
      if (task.status === 'completed') {
        load();
        return;
      }
      setData((prev) => {
        if (task.status === 'canceled') {
          return { ...prev, tasks: prev.tasks.filter((t) => t.id !== task.id) };
        }
        const idx = prev.tasks.findIndex((t) => t.id === task.id);
        const nextTasks = idx >= 0
          ? prev.tasks.map((t, i) => (i === idx ? task : t))
          : [task, ...prev.tasks];
        return { ...prev, tasks: nextTasks };
      });
    });
    return () => unsub();
  }, []);

  useEffect(() => {
    if (!ctxMenu) return;
    const close = () => setCtxMenu(null);
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    window.addEventListener('click', close);
    window.addEventListener('keydown', onKey);
    window.addEventListener('scroll', close, true);
    return () => {
      window.removeEventListener('click', close);
      window.removeEventListener('keydown', onKey);
      window.removeEventListener('scroll', close, true);
    };
  }, [ctxMenu]);

  const activeTasks = (data.tasks || []).filter((t) => t.status !== 'completed' && t.status !== 'canceled');
  const songs: Track[] = (data.items || []).map((it) => ({
    id: it.id, hash: it.hash, title: it.title, artist: it.artist,
    albumName: it.albumName, albumId: it.albumId, albumAudioId: it.albumAudioId,
    coverUrl: it.coverUrl, durationMs: it.durationMs, source: 'downloaded',
    localPath: it.filePath, quality: it.quality,
  }));

  const cancelTask = async (id: string) => {
    try {
      const res = await api('/api/downloads/cancel', { method: 'POST', body: JSON.stringify({ id }) });
      setData((prev) => ({ ...prev, tasks: res.tasks || prev.tasks.filter((t) => t.id !== id) }));
    } catch (e: any) { toast(e.message); }
  };

  const revealFile = async (song: Track) => {
    setCtxMenu(null);
    try {
      await api('/api/downloads/reveal', { method: 'POST', body: JSON.stringify({ id: song.id, path: song.localPath }) });
    } catch (e: any) { toast(e.message); }
  };

  const deleteDownloaded = async (song: Track) => {
    setCtxMenu(null);
    try {
      const res = await api('/api/downloads/delete', { method: 'POST', body: JSON.stringify({ id: song.id }) });
      setData((prev) => ({ ...prev, items: res.items || [] }));
      toast(`已删除本地文件：${song.title}`);
    } catch (e: any) { toast(e.message); }
  };

  const handleRowContextMenu = (e: MouseEvent, song: Track, index: number) => {
    const menuW = 190;
    const menuH = 168;
    const x = Math.min(e.clientX, window.innerWidth - menuW - 8);
    const y = Math.min(e.clientY, window.innerHeight - menuH - 8);
    setCtxMenu({ x: Math.max(8, x), y: Math.max(8, y), song, index });
  };

  const statusText = (t: DownloadTask) => {
    switch (t.status) {
      case 'queued': return '排队等待中...';
      case 'downloading': return t.threads > 1 ? `多线程下载中 (${t.threads} 线程)` : '下载中';
      case 'tagging': return '写入元数据...';
      case 'failed': return `下载失败：${t.error || '网络异常'}`;
      default: return t.status;
    }
  };

  return (
    <div>
      <div class="page-header">
        <div class="page-title">下载管理</div>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          <span style={{ fontSize: 12, color: 'var(--text-secondary)' }}>下载音质</span>
          <select
            class="source-pill"
            style={{ padding: '5px 10px', fontSize: 12 }}
            value={downloadQuality || 'high'}
            onChange={(e) => onChangeDownloadQuality?.(e.currentTarget.value)}
          >
            <option value="high">最高音质 (Hi-Res 优先)</option>
            <option value="flac">无损 FLAC</option>
            <option value="320">高品 320k</option>
            <option value="128">标准 128k</option>
          </select>
          <button class="btn" onClick={() => api('/api/downloads/open-dir').catch((e) => toast(e.message))}>打开下载目录</button>
        </div>
      </div>

      <div style={{ fontSize: 12, color: 'var(--text-muted)', marginBottom: 12 }}>
        保存目录：{data.downloadDir}（若所选最高音质无资源，将自动降级至下一级可用音质）
      </div>

      <div class="tab-bar">
        <div class={`tab-item ${tab === 'downloading' ? 'active' : ''}`} onClick={() => setTab('downloading')}>
          下载中 <span class="tabular" style={{ fontSize: 12, marginLeft: 4 }}>({activeTasks.length})</span>
        </div>
        <div class={`tab-item ${tab === 'downloaded' ? 'active' : ''}`} onClick={() => setTab('downloaded')}>
          已下载 <span class="tabular" style={{ fontSize: 12, marginLeft: 4 }}>({songs.length})</span>
        </div>
      </div>

      {tab === 'downloading' ? (
        activeTasks.length === 0 ? (
          <div style={{ padding: '48px 0', textAlign: 'center', color: 'var(--text-muted)' }}>
            当前没有正在进行的下载任务
          </div>
        ) : (
          <div class="dl-task-list">
            {activeTasks.map((t) => {
              const downgraded = Boolean(
                t.requestedQuality && t.quality &&
                t.requestedQuality.toLowerCase() !== t.quality.toLowerCase() &&
                t.quality !== 'original',
              );
              const pct = Math.max(0, Math.min(100, t.progress || 0));
              return (
                <div key={t.id} class={`dl-task-card ${t.status === 'failed' ? 'failed' : ''}`}>
                  <div class="dl-task-head">
                    <div class="dl-task-title-wrap">
                      <span class="dl-task-title" title={t.title}>{t.title}</span>
                      <span class="dl-task-artist">- {t.artist}</span>
                      <span class="tag-pill">{formatQualityLabel(t.quality)}</span>
                      {downgraded && (
                        <span class="dl-downgrade-hint">自动降级</span>
                      )}
                    </div>
                    <button
                      class="icon-btn"
                      title={t.status === 'failed' ? '移除记录' : '取消下载'}
                      onClick={() => cancelTask(t.id)}
                    >
                      <Icon name="x" size={14} />
                    </button>
                  </div>
                  <div class="dl-progress-track">
                    <div
                      class={`dl-progress-fill ${t.status === 'failed' ? 'failed' : ''}`}
                      style={{ width: `${pct}%` }}
                    />
                  </div>
                  <div class="dl-task-meta tabular">
                    <span>{statusText(t)}</span>
                    <span>
                      {t.totalBytes > 0
                        ? `${formatBytes(t.downloadedBytes)} / ${formatBytes(t.totalBytes)}`
                        : (t.downloadedBytes > 0 ? formatBytes(t.downloadedBytes) : '')}
                      {t.status === 'downloading' && t.speedBps > 0 ? ` · ${formatBytes(t.speedBps)}/s` : ''}
                      {` · ${pct}%`}
                    </span>
                  </div>
                </div>
              );
            })}
          </div>
        )
      ) : (
        <SongTable
          songs={songs}
          currentHash={currentHash}
          favoriteHashes={favSet}
          onPlayList={onPlayList}
          onEnqueueNext={onEnqueueNext}
          onToggleFavorite={onToggleFav}
          onDownload={() => {}}
          onRowContextMenu={handleRowContextMenu}
          emptyText="暂无已下载歌曲（右键已下载歌曲可打开文件所在位置）"
        />
      )}

      {ctxMenu && (
        <div
          class="context-menu"
          style={{ left: `${ctxMenu.x}px`, top: `${ctxMenu.y}px` }}
          onClick={(e) => e.stopPropagation()}
        >
          <div class="context-menu-item" onClick={() => revealFile(ctxMenu.song)}>
            <Icon name="folder-open" size={14} />
            <span>打开文件所在位置</span>
          </div>
          <div class="context-menu-item" onClick={() => { onPlayList(songs, ctxMenu.index); setCtxMenu(null); }}>
            <Icon name="play" size={14} />
            <span>立即播放</span>
          </div>
          <div class="context-menu-item" onClick={() => { onEnqueueNext(ctxMenu.song); setCtxMenu(null); }}>
            <Icon name="plus" size={14} />
            <span>下一首播放</span>
          </div>
          <div class="context-menu-sep" />
          <div class="context-menu-item danger" onClick={() => deleteDownloaded(ctxMenu.song)}>
            <Icon name="trash" size={14} />
            <span>删除本地文件</span>
          </div>
        </div>
      )}
    </div>
  );
}

export function WebDAVView({ currentHash, favSet, onPlayList, onEnqueueNext, onToggleFav, onDownload, toast }: any) {
  const [cfg, setCfg] = useState({ serverUrl: '', username: '', password: '', rootPath: '/', allowSelfSignedCert: false });
  const [showCfg, setShowCfg] = useState(false);
  const [curPath, setCurPath] = useState('/');
  const [items, setItems] = useState<any[]>([]);
  const [err, setErr] = useState('');
  const dirReqRef = useRef(0);

  const loadDir = async (p: string) => {
    const reqId = ++dirReqRef.current;
    setErr('');
    try {
      const res = await api(`/api/webdav/list?path=${encodeURIComponent(p)}`);
      if (reqId !== dirReqRef.current) return;
      setCurPath(p);
      setItems(res.items || []);
    } catch (e: any) {
      if (reqId !== dirReqRef.current) return;
      setErr(e.message);
      setShowCfg(true);
    }
  };

  useEffect(() => {
    api('/api/webdav/config').then((res) => {
      if (res?.config) {
        setCfg(res.config);
        if (res.config.serverUrl) loadDir(res.config.rootPath || '/');
        else setShowCfg(true);
      }
    }).catch((e) => setErr(e.message));
  }, []);

  const saveCfg = async () => {
    try {
      await api('/api/webdav/config', { method: 'POST', body: JSON.stringify(cfg) });
      toast('WebDAV 连接成功并已保存');
      setShowCfg(false);
      loadDir(cfg.rootPath || '/');
    } catch (e: any) { toast(e.message); }
  };

  const dirs = items.filter((i) => i.isDir);
  const songs: Track[] = items.filter((i) => i.isAudio).map((i) => ({
    id: 'webdav_' + i.path, hash: 'webdav_' + i.path, title: i.title || i.name, artist: i.artist || 'WebDAV',
    albumName: curPath, albumId: '', albumAudioId: '', coverUrl: '', durationMs: 0,
    source: 'webdav', webDavPath: i.path,
  }));

  return (
    <div>
      <div class="page-header">
        <div class="page-title">WebDAV 私有云盘</div>
        <div style={{ display: 'flex', gap: 8 }}>
          {curPath !== '/' && <button class="btn" onClick={() => loadDir(curPath.replace(/\/+$/, '').split('/').slice(0, -1).join('/') || '/')}>返回上级</button>}
          <button class="btn btn-primary" onClick={() => setShowCfg(!showCfg)}>{showCfg ? '隐藏配置' : '配置服务器'}</button>
        </div>
      </div>
      {showCfg && (
        <div style={{ background: 'var(--bg-app)', padding: 16, borderRadius: 12, border: '1px solid var(--border)', marginBottom: 16, display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10 }}>
          <input class="input" placeholder="服务器地址（如 https://dav.jianguoyun.com/dav/）" value={cfg.serverUrl} onInput={(e) => setCfg({ ...cfg, serverUrl: e.currentTarget.value })} />
          <input class="input" placeholder="音乐根目录（如 /Music）" value={cfg.rootPath} onInput={(e) => setCfg({ ...cfg, rootPath: e.currentTarget.value })} />
          <input class="input" placeholder="用户名" value={cfg.username} onInput={(e) => setCfg({ ...cfg, username: e.currentTarget.value })} />
          <input class="input" type="password" placeholder="密码 / 授权码（留空保留原密码）" value={cfg.password} onInput={(e) => setCfg({ ...cfg, password: e.currentTarget.value })} />
          <label style={{ display: 'flex', alignItems: 'center', gap: 6, fontSize: 12.5 }}>
            <input type="checkbox" checked={cfg.allowSelfSignedCert} onChange={(e) => setCfg({ ...cfg, allowSelfSignedCert: e.currentTarget.checked })} /> 允许私有 NAS 自签名 SSL 证书
          </label>
          <div style={{ textAlign: 'right' }}>
            <button class="btn btn-primary" onClick={saveCfg}>测试连接并保存</button>
          </div>
        </div>
      )}
      {err && <div style={{ color: 'var(--accent)', marginBottom: 12, fontSize: 13 }}>{err}</div>}
      {dirs.length > 0 && (
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8, marginBottom: 14 }}>
          {dirs.map((d) => (
            <button key={d.path} class="btn" onClick={() => loadDir(d.path)}>📁 {d.name}</button>
          ))}
        </div>
      )}
      <SongTable songs={songs} currentHash={currentHash} favoriteHashes={favSet} onPlayList={onPlayList} onEnqueueNext={onEnqueueNext} onToggleFavorite={onToggleFav} onDownload={onDownload} emptyText="当前目录暂无音频文件" />
    </div>
  );
}

export function HistoryStatsView({ currentHash, favSet, onPlayList, onEnqueueNext, onToggleFav, onDownload }: any) {
  const [data, setData] = useState<any>({ history: [], stats: { totalPlays: 0, totalListenMs: 0, topArtists: [], topSongs: [] } });
  const load = () => api('/api/history').then(setData).catch(() => {});
  useEffect(() => { load(); }, []);
  const songs: Track[] = (data.history || []).map((h: any) => h.track);
  const mins = Math.floor((data.stats?.totalListenMs || 0) / 60000);

  return (
    <div>
      <div class="page-header">
        <div class="page-title">最近播放与听歌统计</div>
        <button class="btn btn-sm" onClick={() => api('/api/history', { method: 'DELETE' }).then(load)}>清空历史</button>
      </div>
      <div class="stat-grid">
        <div class="stat-card">
          <div style={{ fontSize: 12, color: 'var(--text-secondary)' }}>累计播放次数</div>
          <div class="stat-num tabular">{data.stats?.totalPlays || 0}</div>
        </div>
        <div class="stat-card">
          <div style={{ fontSize: 12, color: 'var(--text-secondary)' }}>累计听歌时长</div>
          <div class="stat-num tabular">{mins >= 60 ? `${Math.floor(mins / 60)}小时${mins % 60}分` : `${mins}分钟`}</div>
        </div>
        <div class="stat-card">
          <div style={{ fontSize: 12, color: 'var(--text-secondary)' }}>最常听歌手</div>
          <div class="stat-num" style={{ fontSize: 16 }}>{data.stats?.topArtists?.[0]?.name || '-'}</div>
        </div>
      </div>
      <SongTable songs={songs} currentHash={currentHash} favoriteHashes={favSet} onPlayList={onPlayList} onEnqueueNext={onEnqueueNext} onToggleFavorite={onToggleFav} onDownload={onDownload} emptyText="还没有听歌记录" />
    </div>
  );
}

export function IdentifyView({ onPlayTrack, toast }: { onPlayTrack: (t: Track) => void; toast: (m: string) => void }) {
  const [source, setSource] = useState<'system' | 'mic'>('system');
  const [listening, setListening] = useState(false);
  const [cands, setCands] = useState<any[]>([]);
  const timerRef = useRef<any>(null);
  const activeRef = useRef(false);

  useEffect(() => {
    return () => {
      if (timerRef.current) {
        clearTimeout(timerRef.current);
        timerRef.current = null;
      }
      if (activeRef.current) {
        activeRef.current = false;
        api('/api/identify/stop', { method: 'POST' }).catch(() => {});
      }
    };
  }, []);

  const startIdentify = async () => {
    setCands([]);
    setListening(true);
    activeRef.current = true;
    try {
      await api('/api/identify/start', { method: 'POST', body: JSON.stringify({ source }) });
      if (!activeRef.current) {
        api('/api/identify/stop', { method: 'POST' }).catch(() => {});
        return;
      }
      toast(source === 'system' ? '正在监听电脑系统内录音频（6秒）...' : '正在监听麦克风音频（6秒）...');
      timerRef.current = setTimeout(async () => {
        timerRef.current = null;
        if (!activeRef.current) return;
        try {
          const res = await api('/api/identify/match', { method: 'POST', body: JSON.stringify({ durationMs: 6000 }) });
          if (!activeRef.current) return;
          setCands(res.candidates || []);
          if (!res.candidates?.length) toast('未匹配到歌曲，请确保正在播放音乐后重试');
        } catch (e: any) {
          if (activeRef.current) toast(e.message);
        } finally {
          activeRef.current = false;
          await api('/api/identify/stop', { method: 'POST' }).catch(() => {});
          setListening(false);
        }
      }, 6200);
    } catch (e: any) {
      activeRef.current = false;
      toast(e.message);
      setListening(false);
    }
  };

  return (
    <div>
      <div class="page-header">
        <div class="page-title">听歌识曲</div>
        <div style={{ display: 'flex', gap: 8 }}>
          <button class={`btn ${source === 'system' ? 'btn-primary' : ''}`} onClick={() => setSource('system')}>系统内录 (WASAPI Loopback)</button>
          <button class={`btn ${source === 'mic' ? 'btn-primary' : ''}`} onClick={() => setSource('mic')}>麦克风采集</button>
        </div>
      </div>
      <div style={{ textAlign: 'center', padding: '32px 0' }}>
        <button class="btn btn-primary" style={{ padding: '14px 36px', fontSize: 15, borderRadius: 28 }} disabled={listening} onClick={startIdentify}>
          {listening ? '正在采集并识别中...' : '开始听歌识曲'}
        </button>
      </div>
      {cands.map((c, idx) => (
        <div key={idx} class="field-row">
          <div>
            <div style={{ fontWeight: 600 }}>{c.name} - {c.singer}</div>
            <div class="tabular" style={{ fontSize: 12, color: 'var(--text-muted)' }}>置信度 {Math.round((1 - c.dist) * 100)}% · {formatTime(c.duration_ms)}</div>
          </div>
          <button class="btn btn-sm btn-primary" onClick={() => onPlayTrack({
            id: c.album_audio_id || c.hash, hash: c.hash, title: c.name, artist: c.singer,
            albumName: c.album_name, albumId: c.album_id, albumAudioId: c.album_audio_id,
            coverUrl: c.cover, durationMs: c.duration_ms, source: 'kugou',
          })}>立即播放</button>
        </div>
      ))}
    </div>
  );
}

export function MVPlayerView({
  queue,
  index,
  urls,
  qualities,
  selectedQuality,
  loading,
  error,
  audioPlaying,
  immersiveOpen,
  onVideoPlay,
  onSelectIndex,
  onSelectQuality,
  onRemoveIndex,
  onAllUrlsFailed,
  onBack,
}: {
  queue: MVItem[];
  index: number;
  urls: string[];
  qualities: MVQualityOption[];
  selectedQuality: string;
  loading: boolean;
  error?: string;
  audioPlaying: boolean;
  immersiveOpen: boolean;
  onVideoPlay: () => void;
  onSelectIndex: (idx: number) => void;
  onSelectQuality: (key: string) => void;
  onRemoveIndex: (idx: number) => void;
  onAllUrlsFailed: () => void;
  onBack: () => void;
}) {
  const [autoNext, setAutoNext] = useState(true);
  const [urlIdx, setUrlIdx] = useState(0);
  const videoRef = useRef<HTMLVideoElement>(null);
  const resumeTimeRef = useRef<number | null>(null);
  const unmountedRef = useRef(false);
  const current = queue[index] || queue[0];

  useEffect(() => {
    setUrlIdx(0);
  }, [urls, index]);

  useEffect(() => {
    resumeTimeRef.current = null;
  }, [index]);

  useEffect(() => {
    if ((audioPlaying || immersiveOpen) && videoRef.current && !videoRef.current.paused) {
      videoRef.current.pause();
    }
  }, [audioPlaying, immersiveOpen]);

  useEffect(() => {
    unmountedRef.current = false;
    return () => {
      unmountedRef.current = true;
      const vid = videoRef.current;
      if (vid) {
        try {
          vid.pause();
          vid.removeAttribute('src');
          vid.load();
        } catch {
          // ignore cleanup errors
        }
      }
      if (document.fullscreenElement) {
        document.exitFullscreen().catch(() => {});
      }
    };
  }, []);

  if (!current) return null;

  const activeUrl = urls[urlIdx] || '';
  const hasQueue = queue.length > 1;
  const hasPrev = index > 0;
  const hasNext = index + 1 < queue.length;

  const handleEnded = () => {
    if (unmountedRef.current) return;
    if (autoNext && hasNext) {
      onSelectIndex(index + 1);
    }
  };

  const handleVideoError = () => {
    if (unmountedRef.current) return;
    if (urlIdx + 1 < urls.length) {
      setUrlIdx((prev) => prev + 1);
    } else {
      onAllUrlsFailed();
    }
  };

  const handleQualityChange = (nextKey: string) => {
    if (videoRef.current && videoRef.current.currentTime > 1) {
      resumeTimeRef.current = videoRef.current.currentTime;
    }
    onSelectQuality(nextKey);
  };

  const toggleFullscreen = () => {
    const vid = videoRef.current;
    if (!vid) return;
    if (document.fullscreenElement) {
      document.exitFullscreen().catch(() => {});
    } else {
      vid.requestFullscreen().catch(() => {});
    }
  };

  return (
    <div class="mv-theater-page">
      <div class="page-header" style={{ marginBottom: 14 }}>
        <div style={{ minWidth: 0, flex: 1 }}>
          <div class="page-title" style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{current.title}</span>
            {current.source === 'netease' && <span class="tag-pill">网易云 MV</span>}
            {current.source === 'kugou' && <span class="tag-pill">酷狗 MV</span>}
          </div>
          <div style={{ fontSize: 12.5, color: 'var(--text-secondary)', marginTop: 4 }}>
            {current.artist || '未知歌手'}
            {hasQueue && (
              <span class="tabular" style={{ marginLeft: 10, color: 'var(--text-muted)' }}>
                连播队列 {index + 1} / {queue.length}
              </span>
            )}
          </div>
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexShrink: 0, flexWrap: 'wrap' }}>
          {qualities.length > 0 && (
            <select
              class="select"
              style={{ height: 28, fontSize: 12, padding: '0 8px' }}
              title="切换 MV 清晰度"
              value={selectedQuality}
              onChange={(e) => handleQualityChange(e.currentTarget.value)}
            >
              {qualities.map((q) => (
                <option key={q.key} value={q.key}>{q.label}</option>
              ))}
            </select>
          )}
          {hasQueue && (
            <>
              <button class="btn btn-sm" disabled={!hasPrev} onClick={() => hasPrev && onSelectIndex(index - 1)}>
                <Icon name="prev" size={13} /> 上一个
              </button>
              <button class="btn btn-sm" disabled={!hasNext} onClick={() => hasNext && onSelectIndex(index + 1)}>
                下一个 <Icon name="next" size={13} />
              </button>
              <label style={{ display: 'inline-flex', alignItems: 'center', gap: 5, fontSize: 12, color: 'var(--text-secondary)', cursor: 'pointer' }}>
                <input type="checkbox" checked={autoNext} onChange={(e) => setAutoNext(e.currentTarget.checked)} />
                自动连播
              </label>
            </>
          )}
          {activeUrl && (
            <button class="btn btn-sm" title="全屏播放" onClick={toggleFullscreen}>
              全屏
            </button>
          )}
          <button class="btn btn-sm" onClick={() => {
            if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
            onBack();
          }}>返回</button>
        </div>
      </div>

      <div class={`mv-theater-layout ${hasQueue ? 'with-queue' : ''}`}>
        <div class="mv-stage">
          {loading ? (
            <div class="mv-stage-placeholder">正在解析高清 MV 地址...</div>
          ) : error || !activeUrl ? (
            <div class="mv-stage-placeholder">
              <div>{error || '暂无法播放该 MV'}</div>
              {hasNext && (
                <button class="btn btn-primary btn-sm" style={{ marginTop: 12 }} onClick={() => onSelectIndex(index + 1)}>
                  播放下一个 MV
                </button>
              )}
            </div>
          ) : (
            <video
              ref={videoRef}
              key={`${current.mvHash}_${selectedQuality}_${activeUrl}`}
              src={mediaProxyUrl(activeUrl)}
              controls
              autoPlay
              onPlay={onVideoPlay}
              onLoadedMetadata={() => {
                if (resumeTimeRef.current != null && videoRef.current) {
                  const target = resumeTimeRef.current;
                  resumeTimeRef.current = null;
                  if (target > 0 && (!videoRef.current.duration || target < videoRef.current.duration - 1)) {
                    videoRef.current.currentTime = target;
                  }
                }
              }}
              onEnded={handleEnded}
              onError={handleVideoError}
              class="mv-video"
            />
          )}
        </div>

        {hasQueue && (
          <aside class="mv-queue-panel">
            <div class="mv-queue-header">
              <span>待播列表</span>
              <span class="tabular" style={{ color: 'var(--text-muted)', fontSize: 12 }}>{index + 1}/{queue.length}</span>
            </div>
            <div class="mv-queue-list">
              {queue.map((item, idx) => {
                const active = idx === index;
                return (
                  <div
                    key={`${item.mvHash}_${idx}`}
                    class={`mv-queue-item ${active ? 'active' : ''}`}
                    onClick={() => onSelectIndex(idx)}
                  >
                    <div class="mv-queue-thumb">
                      {item.coverUrl ? (
                        <img src={coverProxyUrl(item.coverUrl)} alt="" loading="lazy" />
                      ) : (
                        <Icon name="mv" size={16} />
                      )}
                      {item.durationMs > 0 && <span class="mv-queue-dur tabular">{formatTime(item.durationMs)}</span>}
                    </div>
                    <div class="mv-queue-meta">
                      <div class="mv-queue-title" title={item.title}>{active ? '▶ ' : ''}{item.title}</div>
                      <div class="mv-queue-sub">{item.artist || '未知歌手'}</div>
                    </div>
                    <button
                      class="icon-btn"
                      title="从待播列表移除"
                      style={{ width: 24, height: 24, flexShrink: 0 }}
                      onClick={(e) => { e.stopPropagation(); onRemoveIndex(idx); }}
                    >
                      <Icon name="trash" size={12} />
                    </button>
                  </div>
                );
              })}
            </div>
          </aside>
        )}
      </div>
    </div>
  );
}

export function SettingsView({
  settings,
  appMeta,
  onSave,
  toast,
}: {
  settings: AppSettings;
  appMeta: any;
  onSave: (s: AppSettings) => void;
  toast: (m: string) => void;
}) {
  const [cacheInfo, setCacheInfo] = useState({ imageCacheBytes: 0, playCacheBytes: 0 });
  const [updateRes, setUpdateRes] = useState<any>(null);

  const loadCache = () => api('/api/cache/info').then(setCacheInfo).catch(() => {});
  useEffect(() => { loadCache(); }, []);

  const patch = (p: Partial<AppSettings>) => onSave({ ...settings, ...p });
  const patchLrc = (p: Partial<AppSettings['desktopLyrics']>) =>
    onSave({ ...settings, desktopLyrics: { ...settings.desktopLyrics, ...p } });

  return (
    <div style={{ maxWidth: 740 }}>
      <div class="page-title" style={{ marginBottom: 14 }}>设置</div>

      <div class="field-row">
        <div>
          <div style={{ fontWeight: 600 }}>外观模式</div>
          <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>支持浅色 / 炭黑深色模式无缝切换</div>
        </div>
        <div style={{ display: 'flex', gap: 6 }}>
          {[{ id: 'light', label: '浅色' }, { id: 'dark', label: '深色' }].map((m) => (
            <button key={m.id} class={`btn btn-sm ${settings.themeMode === m.id ? 'btn-primary' : ''}`} onClick={() => patch({ themeMode: m.id })}>{m.label}</button>
          ))}
        </div>
      </div>

      <div class="field-row">
        <div>
          <div style={{ fontWeight: 600 }}>主题皮肤</div>
          <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>网易云经典红 / 酷狗清凉蓝 / 易格活力橙</div>
        </div>
        <div style={{ display: 'flex', gap: 6 }}>
          {[{ id: 'netease', label: '网易云红' }, { id: 'kugou', label: '酷狗蓝' }, { id: 'ecells', label: '易格橙' }].map((sk) => (
            <button key={sk.id} class={`btn btn-sm ${settings.skin === sk.id ? 'btn-primary' : ''}`} onClick={() => patch({ skin: sk.id })}>{sk.label}</button>
          ))}
        </div>
      </div>

      <div class="field-row">
        <div><div style={{ fontWeight: 600 }}>界面字体缩放</div></div>
        <div style={{ display: 'flex', gap: 6 }}>
          {[1.0, 1.1, 1.2].map((sc) => (
            <button key={sc} class={`btn btn-sm ${Math.abs(settings.fontScale - sc) < 0.02 ? 'btn-primary' : ''}`} onClick={() => patch({ fontScale: sc })}>{Math.round(sc * 100)}%</button>
          ))}
        </div>
      </div>

      <div class="field-row">
        <div>
          <div style={{ fontWeight: 600 }}>独立桌面悬浮歌词（Win32 原生透明窗）</div>
          <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>支持锁定鼠标穿透、双行翻译、字号与高亮色自定义</div>
        </div>
        <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
          <label><input type="checkbox" checked={settings.desktopLyrics.enabled} onChange={(e) => patchLrc({ enabled: e.currentTarget.checked })} /> 显示</label>
          <label><input type="checkbox" checked={settings.desktopLyrics.locked} onChange={(e) => patchLrc({ locked: e.currentTarget.checked })} /> 锁定穿透</label>
          <label><input type="checkbox" checked={settings.desktopLyrics.dualLine} onChange={(e) => patchLrc({ dualLine: e.currentTarget.checked })} /> 双行</label>
        </div>
      </div>

      <div class="field-row">
        <span>桌面歌词字号（{settings.desktopLyrics.fontSize}px）与高亮配色</span>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
          <input type="range" min={18} max={44} value={settings.desktopLyrics.fontSize} onInput={(e) => patchLrc({ fontSize: Number(e.currentTarget.value) })} />
          <input type="color" value={settings.desktopLyrics.activeColor} onInput={(e) => patchLrc({ activeColor: e.currentTarget.value })} />
        </div>
      </div>

      <div class="field-row">
        <div>
          <div style={{ fontWeight: 600 }}>默认下载音质</div>
          <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>优先下载所选音质，不存在时自动降级至下一级</div>
        </div>
        <select
          class="source-pill"
          style={{ padding: '5px 10px', fontSize: 12 }}
          value={settings.downloadQuality || 'high'}
          onChange={(e) => patch({ downloadQuality: e.currentTarget.value })}
        >
          <option value="high">最高音质 (Hi-Res 优先)</option>
          <option value="flac">无损 FLAC</option>
          <option value="320">高品 320k</option>
          <option value="128">标准 128k</option>
        </select>
      </div>

      <div class="field-row">
        <div>
          <div style={{ fontWeight: 600 }}>下载位置</div>
          <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>{settings.downloadDir}</div>
        </div>
        <button class="btn btn-sm" onClick={async () => {
          try {
            const res = await api('/api/local/pick-dir');
            if (res.dir) patch({ downloadDir: res.dir });
          } catch (e: any) { toast(e.message); }
        }}>更改目录</button>
      </div>

      <div class="field-row">
        <span>启动时自动领取酷狗概念版每日 VIP</span>
        <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
          <input type="checkbox" checked={settings.autoClaimVip} onChange={(e) => patch({ autoClaimVip: e.currentTarget.checked })} />
          <button class="btn btn-sm" onClick={async () => {
            try {
              await api('/api/vip/claim', { method: 'POST' });
              toast('已发起每日 VIP 领取');
            } catch (e: any) { toast(e.message); }
          }}>立即领取</button>
        </div>
      </div>

      <div class="field-row">
        <span>系统集成（开机自启 / 关闭最小化到托盘）</span>
        <div style={{ display: 'flex', gap: 12 }}>
          <label><input type="checkbox" checked={settings.launchAtStartup} onChange={(e) => patch({ launchAtStartup: e.currentTarget.checked })} /> 开机自启</label>
          <label><input type="checkbox" checked={settings.closeToTray} onChange={(e) => patch({ closeToTray: e.currentTarget.checked })} /> 关闭到托盘</label>
        </div>
      </div>

      <div class="field-row">
        <div>
          <div style={{ fontWeight: 600 }}>缓存空间管理</div>
          <div class="tabular" style={{ fontSize: 12, color: 'var(--text-muted)' }}>
            封面缓存 {(cacheInfo.imageCacheBytes / 1048576).toFixed(1)} MB · 播放缓存 {(cacheInfo.playCacheBytes / 1048576).toFixed(1)} MB
          </div>
        </div>
        <button class="btn btn-sm" onClick={async () => {
          try {
            await api('/api/cache/info', { method: 'DELETE' });
            loadCache();
            toast('缓存已清理');
          } catch (e: any) { toast(e.message); }
        }}>一键清理缓存</button>
      </div>

      <div class="field-row" style={{ borderBottom: 'none' }}>
        <div>
          <div style={{ fontWeight: 600 }}>{appMeta?.name || '易格音乐'} Windows 版 v{appMeta?.version || '2.3.0'} ({appMeta?.arch || 'x64'})</div>
          <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>
            {updateRes ? (updateRes.hasUpdate ? `发现新版本 v${updateRes.latestVersion}` : '当前已是最新版本') : '纯 Go 轻量化内核 · 适配 Win7 ~ Win11'}
          </div>
        </div>
        <div style={{ display: 'flex', gap: 8 }}>
          <button class="btn btn-sm" onClick={async () => {
            try {
              const r = await api('/api/update/check');
              setUpdateRes(r.info);
              toast(r.info?.hasUpdate ? `发现新版本 v${r.info.latestVersion}` : '当前已是最新版本');
            } catch (e: any) { toast(e.message); }
          }}>检查更新</button>
          {updateRes?.hasUpdate && (
            <button class="btn btn-sm btn-primary" onClick={() => {
              const target = String(updateRes.downloadUrl || updateRes.releaseUrl || '');
              if (!/^https?:\/\//i.test(target)) {
                toast('无效的更新下载链接');
                return;
              }
              api('/api/open-url', { method: 'POST', body: JSON.stringify({ url: target }) }).catch((e) => toast(e.message));
            }}>前往下载</button>
          )}
        </div>
      </div>
    </div>
  );
}
