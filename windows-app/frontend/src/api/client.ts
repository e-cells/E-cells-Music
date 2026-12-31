export interface Track {
  id: string;
  hash: string;
  title: string;
  artist: string;
  albumName: string;
  albumId: string;
  albumAudioId: string;
  coverUrl: string;
  durationMs: number;
  source: string;
  localPath?: string;
  streamUrl?: string;
  webDavPath?: string;
  quality?: string;
  mvHash?: string;
  fileId?: number;
}

export interface MVQualityOption {
  key: string;
  label: string;
  hash?: string;
  bitrate?: number;
  urls?: string[];
}

export interface MVItem {
  id: string;
  mvHash: string;
  title: string;
  artist: string;
  coverUrl: string;
  durationMs: number;
  playCount?: number;
  source: 'kugou' | 'netease';
  resolutionHashes?: Record<string, string>;
}

export interface LyricWord {
  timeMs: number;
  durationMs: number;
  text: string;
}

export interface LyricLine {
  timeMs: number;
  durationMs: number;
  text: string;
  translation?: string;
  romanization?: string;
  words?: LyricWord[];
}

export interface EffectsConfig {
  eqEnabled: boolean;
  eqLevels: number[];
  eqPreset: string;
  profileName: string;
  bassBoost: boolean;
  bassStrength: number;
  surround: boolean;
  surroundStrength: number;
  loudnessEnabled: boolean;
  loudnessGainDb: number;
  speed: number;
  volume: number;
  muted: boolean;
}

export interface PlayerState {
  playing: boolean;
  buffering: boolean;
  currentTrack: Track | null;
  currentIndex: number;
  queue: Track[];
  positionMs: number;
  durationMs: number;
  mode: 'sequence' | 'shuffle' | 'repeat_one';
  quality: string;
  effects: EffectsConfig;
  sleepUntilUnix: number;
  lastError?: string;
}

export interface DesktopLyricsSettings {
  enabled: boolean;
  locked: boolean;
  dualLine: boolean;
  fontSize: number;
  fontFamily: string;
  activeColor: string;
  inactiveColor: string;
  outlineColor: string;
  opacity: number;
}

export interface AppSettings {
  themeMode: string;
  skin: string;
  fontScale: number;
  audioQuality: string;
  downloadQuality: string;
  downloadDir: string;
  localMusicDirs: string[];
  autoClaimVip: boolean;
  closeToTray: boolean;
  launchAtStartup: boolean;
  globalHotkeys: boolean;
  lyricOffsetMs: number;
  effects: EffectsConfig;
  desktopLyrics: DesktopLyricsSettings;
  webdav: {
    serverUrl: string;
    username: string;
    password?: string;
    rootPath: string;
    allowSelfSignedCert: boolean;
  };
}

export interface DownloadTask {
  id: string;
  hash: string;
  title: string;
  artist: string;
  quality: string;
  requestedQuality?: string;
  downloadedBytes: number;
  totalBytes: number;
  speedBps: number;
  threads: number;
  progress: number;
  status: 'queued' | 'downloading' | 'tagging' | 'completed' | 'failed' | 'canceled' | string;
  error?: string;
  createdAt?: number;
}

export interface DownloadedItem {
  id: string;
  hash: string;
  title: string;
  artist: string;
  albumName: string;
  albumId: string;
  albumAudioId: string;
  coverUrl: string;
  quality: string;
  filePath: string;
  fileSize: number;
  durationMs: number;
  downloadedAt: number;
  tagsEmbedded?: boolean;
}

const urlParams = new URLSearchParams(window.location.search);
export const APP_TOKEN = urlParams.get('token') || '';
if (urlParams.has('token')) {
  urlParams.delete('token');
  const nextQuery = urlParams.toString();
  const nextUrl = window.location.pathname + (nextQuery ? `?${nextQuery}` : '') + window.location.hash;
  try {
    window.history.replaceState(null, '', nextUrl);
  } catch {
    // ignore in restricted environments
  }
}

export interface ProgressSnapshot {
  positionMs: number;
  durationMs: number;
}

type ProgressListener = () => void;

class ProgressStore {
  private snap: ProgressSnapshot = { positionMs: 0, durationMs: 0 };
  private listeners = new Set<ProgressListener>();

  get(): ProgressSnapshot {
    return this.snap;
  }

  set(positionMs: number, durationMs?: number) {
    const nextDur = durationMs && durationMs > 0 ? durationMs : this.snap.durationMs;
    if (this.snap.positionMs === positionMs && this.snap.durationMs === nextDur) return;
    this.snap = { positionMs, durationMs: nextDur };
    this.listeners.forEach((fn) => fn());
  }

  subscribe(fn: ProgressListener): () => void {
    this.listeners.add(fn);
    return () => { this.listeners.delete(fn); };
  }
}

export const progressStore = new ProgressStore();

type DownloadTaskListener = (task: DownloadTask) => void;
class DownloadEventBus {
  private listeners = new Set<DownloadTaskListener>();
  emit(task: DownloadTask) {
    this.listeners.forEach((fn) => fn(task));
  }
  subscribe(fn: DownloadTaskListener): () => void {
    this.listeners.add(fn);
    return () => { this.listeners.delete(fn); };
  }
}
export const downloadBus = new DownloadEventBus();

export function formatBytes(bytes: number): string {
  if (!bytes || bytes <= 0) return '0 B';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

export function formatQualityLabel(q?: string): string {
  const s = String(q || '').toLowerCase();
  switch (s) {
    case 'high':
    case 'hires':
      return 'Hi-Res';
    case 'flac':
    case 'lossless':
    case 'sq':
      return '无损 FLAC';
    case '320':
    case 'hq':
    case 'exhigh':
      return '高品 320k';
    case 'higher':
      return '较高 192k';
    case '128':
    case 'standard':
      return '标准 128k';
    case 'original':
      return '原文件';
    default:
      return q ? q.toUpperCase() : '标准';
  }
}

export function isTrackLiked(song: { hash?: string; id?: string | number } | null | undefined, favSet: Set<string>): boolean {
  if (!song) return false;
  if (song.hash && favSet.has(String(song.hash).toLowerCase())) return true;
  if (song.id != null && song.id !== '' && favSet.has(String(song.id).toLowerCase())) return true;
  return false;
}

export function isTrackPlaying(song: { hash?: string; id?: string | number }, currentKey?: string): boolean {
  if (!currentKey) return false;
  const cur = String(currentKey).toLowerCase();
  return (Boolean(song.hash) && String(song.hash).toLowerCase() === cur)
    || (song.id != null && song.id !== '' && String(song.id).toLowerCase() === cur);
}

export function coverProxyUrl(coverUrl?: string, localPath?: string): string {
  const qs = new URLSearchParams();
  qs.set('token', APP_TOKEN);
  if (localPath) qs.set('local', localPath);
  if (coverUrl) qs.set('url', coverUrl.replace('{size}', '400'));
  return `/api/cover?${qs.toString()}`;
}

export function mediaProxyUrl(rawUrl: string): string {
  const qs = new URLSearchParams();
  qs.set('token', APP_TOKEN);
  qs.set('url', rawUrl);
  return `/api/proxy/media?${qs.toString()}`;
}

export async function api<T = any>(path: string, opts: RequestInit = {}): Promise<T> {
  const headers = new Headers(opts.headers || {});
  headers.set('X-App-Token', APP_TOKEN);
  if (opts.body && !headers.has('Content-Type')) {
    headers.set('Content-Type', 'application/json');
  }
  const resp = await fetch(path, { ...opts, headers });
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok) {
    throw new Error(data.error || `请求失败 (${resp.status})`);
  }
  return data as T;
}

export function connectSSE(
  onMessage: (event: string, data: any) => void,
  onReconnect?: () => void,
): EventSource {
  const es = new EventSource(`/api/events?token=${encodeURIComponent(APP_TOKEN)}`);
  let openedOnce = false;
  es.onopen = () => {
    if (openedOnce && onReconnect) {
      onReconnect();
    }
    openedOnce = true;
  };
  es.onmessage = (ev) => {
    try {
      const parsed = JSON.parse(ev.data);
      onMessage(parsed.event, parsed.data);
    } catch {
      // ignore malformed event
    }
  };
  return es;
}

export function formatTime(ms: number): string {
  if (!ms || ms < 0) return '00:00';
  const totalSec = Math.floor(ms / 1000);
  const m = Math.floor(totalSec / 60);
  const s = totalSec % 60;
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

export function formatPlayCount(n?: number): string {
  if (!n || n <= 0) return '';
  if (n >= 100000000) return `${(n / 100000000).toFixed(1)}亿`;
  if (n >= 10000) return `${(n / 10000).toFixed(1)}万`;
  return String(n);
}

export function getSongSelectKey(song: Track, idx: number): string {
  return song.hash || song.id || `${song.title}_${song.artist}_${idx}`;
}

export function extractKuGouDetailHashes(raw: any): Record<string, string> {
  const out: Record<string, string> = {};
  if (!raw || typeof raw !== 'object') return out;
  const data = raw.data ?? raw;
  const entry = Array.isArray(data) ? (data[0] || {}) : data;
  if (!entry || typeof entry !== 'object') return out;

  const keyMap: Record<string, string> = {
    fhd_hash: 'shd',
    hd_hash: 'hd',
    qhd_hash: 'hd',
    mkv_qhd_hash: 'hd',
    sd_hash: 'sd',
    ld_hash: 'sd',
    mkv_sd_hash: 'sd',
    FhdHash: 'shd',
    HdHash: 'hd',
    SdHash: 'sd',
  };
  for (const container of [entry.h264, entry.h265, entry]) {
    if (!container || typeof container !== 'object') continue;
    for (const [k, q] of Object.entries(keyMap)) {
      const h = String(container[k] || '').trim();
      if (h && !out[q]) out[q] = h;
    }
  }
  return out;
}

export function extractKuGouMVUrls(res: any, hash: string): { urls: string[]; qualities: MVQualityOption[] } {
  const addUnique = (arr: string[], u?: any) => {
    const s = String(u || '').trim();
    if (/^https?:\/\//i.test(s) && !arr.includes(s)) arr.push(s);
  };
  const urls: string[] = [];
  const qualities: MVQualityOption[] = [];
  if (!res || typeof res !== 'object') return { urls, qualities };

  const data = (res.data && typeof res.data === 'object' && !Array.isArray(res.data)) ? res.data : res;
  const lower = String(hash || '').toLowerCase();
  const upper = String(hash || '').toUpperCase();
  const byHash = data[lower] || data[upper] || res[lower] || res[upper];
  if (byHash && typeof byHash === 'object') {
    addUnique(urls, byHash.downurl);
    addUnique(urls, byHash.url);
    if (Array.isArray(byHash.backupdownurl)) {
      byHash.backupdownurl.forEach((u: any) => addUnique(urls, u));
    }
  }

  // 分档结构：data.shd/uhd/hd/sd 或 mvdata.sq/rq/hd/sd/le
  const mvdata = (data.mvdata && typeof data.mvdata === 'object')
    ? data.mvdata
    : (res.mvdata && typeof res.mvdata === 'object' ? res.mvdata : data);

  const tierDefs: Array<{ keys: string[]; key: string; label: string }> = [
    { keys: ['shd', 'sq', 'fhd'], key: 'shd', label: '1080P 超清' },
    { keys: ['uhd', 'rq'], key: 'uhd', label: '超清蓝光' },
    { keys: ['hd'], key: 'hd', label: '720P 高清' },
    { keys: ['sd', 'le'], key: 'sd', label: '480P 标清' },
  ];
  for (const td of tierDefs) {
    const tierUrls: string[] = [];
    for (const k of td.keys) {
      const entry = mvdata?.[k] || data?.[k];
      if (entry && typeof entry === 'object') {
        addUnique(tierUrls, entry.downurl);
        addUnique(tierUrls, entry.url);
        if (Array.isArray(entry.backupdownurl)) {
          entry.backupdownurl.forEach((u: any) => addUnique(tierUrls, u));
        }
      }
    }
    if (tierUrls.length > 0) {
      qualities.push({ key: td.key, label: td.label, urls: tierUrls });
      tierUrls.forEach((u) => addUnique(urls, u));
    }
  }

  addUnique(urls, data.url);
  addUnique(urls, res.url);
  return { urls, qualities };
}

export function extractKuGouMVArray(raw: any): MVItem[] {
  const candidates = Array.isArray(raw)
    ? raw
    : raw?.lists || raw?.list || raw?.info || raw?.data?.lists || raw?.data?.list || raw?.data?.info || [];
  if (!Array.isArray(candidates)) return [];
  const out: MVItem[] = [];
  for (let i = 0; i < candidates.length; i++) {
    const m = candidates[i];
    if (!m || typeof m !== 'object') continue;
    const resHashes = extractKuGouDetailHashes(m);
    const mvHash = String(
      m.MvHash || m.mv_hash || m.hash || m.mkv_hash || resHashes.sd || resHashes.hd || resHashes.shd || '',
    ).trim();
    if (!mvHash) continue;
    const rawPic = String(m.cover || m.hdpic || m.img || m.Pic || m.pic || '').trim();
    const coverUrl = rawPic && !/^https?:\/\//i.test(rawPic)
      ? `https://imge.kugou.com/mvhdpic/400/${rawPic}`
      : rawPic.replace('{size}', '400');
    const title = String(m.MvName || m.title || m.video_name || m.FileName || 'MV').replace(/<\/?em>/g, '');
    const artist = String(m.SingerName || m.author_name || m.singername || '').replace(/<\/?em>/g, '');
    let dur = Number(m.Duration || m.duration || m.timelen || 0);
    if (dur > 0 && dur < 10000) dur *= 1000;
    const pc = Number(m.PlayCount || m.play_count || m.historyheat || 0);
    out.push({
      id: String(m.MvID || m.mv_id || mvHash || i),
      mvHash,
      title,
      artist,
      coverUrl,
      durationMs: dur,
      playCount: pc > 0 ? pc : undefined,
      source: 'kugou',
      resolutionHashes: Object.keys(resHashes).length > 0 ? resHashes : undefined,
    });
  }
  return out;
}

export function normalizeKuGouSong(raw: any): Track | null {
  if (!raw || typeof raw !== 'object') return null;
  const hash =
    raw.hash ||
    raw.FileHash ||
    raw.HQFileHash ||
    raw.SQFileHash ||
    raw.audio_info?.hash ||
    raw.audio_info?.hash_128 ||
    raw.deprecated?.hash ||
    '';
  if (!hash) return null;

  let title = raw.songname || raw.SongName || raw.name || raw.OriSongName || raw.base?.audio_name || raw.filename || '';
  let artist = raw.singername || raw.SingerName || raw.author_name || raw.base?.author_name || '';
  if (!artist && Array.isArray(raw.singerinfo) && raw.singerinfo.length > 0) {
    artist = raw.singerinfo
      .map((s: any) => s?.name || s?.author_name || '')
      .filter(Boolean)
      .join('、');
  }
  const splitSource = typeof raw.filename === 'string' && raw.filename.includes(' - ')
    ? raw.filename
    : (typeof title === 'string' && title.includes(' - ') ? title : '');
  if (!artist && splitSource) {
    const parts = splitSource.split(' - ');
    artist = parts[0].trim();
    if (!title || title === splitSource) title = parts.slice(1).join(' - ').trim();
  }
  if (!title) title = '未知歌曲';
  if (!artist) artist = '未知歌手';

  let dur = Number(
    raw.duration ||
    raw.Duration ||
    raw.timelen ||
    raw.time_length ||
    raw.audio_info?.duration ||
    raw.audio_info?.duration_128 ||
    raw.audio_info?.duration_320 ||
    raw.audio_info?.duration_flac ||
    0,
  );
  if (dur > 0 && dur < 10000) dur *= 1000;

  const cover =
    raw.sizable_cover ||
    raw.union_cover ||
    raw.trans_param?.union_cover ||
    raw.album_sizable_cover ||
    raw.album_info?.sizable_cover ||
    raw.img ||
    raw.cover ||
    raw.Image ||
    '';

  const rawFileId = Number(raw.fileid ?? raw.file_id ?? 0);

  return {
    id: String(raw.album_audio_id || raw.MixSongID || raw.mixsongid || hash),
    hash: String(hash),
    title: String(title).replace(/<\/?em>/g, ''),
    artist: String(artist).replace(/<\/?em>/g, ''),
    albumName: String(raw.album_name || raw.AlbumName || raw.album_info?.album_name || ''),
    albumId: String(raw.album_id || raw.AlbumID || raw.album_info?.album_id || ''),
    albumAudioId: String(raw.album_audio_id || raw.MixSongID || raw.mixsongid || ''),
    coverUrl: String(cover).replace('{size}', '400'),
    durationMs: dur,
    source: 'kugou',
    mvHash: String(raw.mvhash || raw.MvHash || raw.mv_hash || ''),
    fileId: rawFileId > 0 ? rawFileId : undefined,
  };
}

export function extractSongArray(raw: any): Track[] {
  const candidates =
    Array.isArray(raw)
      ? raw
      : raw?.lists ||
        raw?.list ||
        raw?.songs ||
        raw?.song_list ||
        raw?.songlist ||
        raw?.info ||
        raw?.data?.list ||
        raw?.data?.lists ||
        raw?.data?.song_list ||
        raw?.data?.songlist ||
        raw?.data?.info ||
        [];
  if (!Array.isArray(candidates)) return [];
  const out: Track[] = [];
  for (const item of candidates) {
    const t = normalizeKuGouSong(item);
    if (t) out.push(t);
  }
  return out;
}
