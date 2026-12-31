import { useEffect, useState } from 'preact/hooks';
import { Track, coverProxyUrl, formatTime, getSongSelectKey, isTrackLiked, isTrackPlaying } from '../api/client';
import { Icon } from './Icons';

function SongThumb({ coverUrl, localPath }: { coverUrl?: string; localPath?: string }) {
  const [failed, setFailed] = useState(false);
  const hasSource = Boolean(coverUrl || localPath);

  useEffect(() => {
    setFailed(false);
  }, [coverUrl, localPath]);

  if (!hasSource || failed) {
    return (
      <span class="song-thumb song-thumb-placeholder">
        <Icon name="music" size={16} />
      </span>
    );
  }
  return (
    <img
      class="song-thumb"
      alt=""
      loading="lazy"
      src={coverProxyUrl(coverUrl, localPath)}
      onError={() => setFailed(true)}
    />
  );
}

interface Props {
  songs: Track[];
  currentHash?: string;
  favoriteHashes: Set<string>;
  onPlayList: (songs: Track[], index: number) => void;
  onEnqueueNext: (t: Track) => void;
  onToggleFavorite: (t: Track) => void;
  onDownload: (t: Track) => void;
  onOpenMV?: (t: Track) => void;
  onOpenComments?: (t: Track) => void;
  onRowContextMenu?: (e: MouseEvent, song: Track, index: number) => void;
  emptyText?: string;
  selectable?: boolean;
  selectedKeys?: Set<string>;
  onToggleSelect?: (key: string) => void;
  onToggleSelectAll?: () => void;
}

export function SongTable({
  songs,
  currentHash,
  favoriteHashes,
  onPlayList,
  onEnqueueNext,
  onToggleFavorite,
  onDownload,
  onOpenMV,
  onOpenComments,
  onRowContextMenu,
  emptyText = '暂无歌曲',
  selectable = false,
  selectedKeys,
  onToggleSelect,
  onToggleSelectAll,
}: Props) {
  if (!songs.length) {
    return <div style={{ padding: '48px 0', textAlign: 'center', color: 'var(--text-muted)' }}>{emptyText}</div>;
  }
  const allSelected = selectable && songs.length > 0 && songs.every((s, i) => selectedKeys?.has(getSongSelectKey(s, i)));
  return (
    <table class="song-table">
      <thead>
        <tr>
          {selectable && (
            <th style={{ width: 38, textAlign: 'center' }}>
              <input
                type="checkbox"
                class="batch-checkbox"
                checked={Boolean(allSelected)}
                onChange={() => onToggleSelectAll && onToggleSelectAll()}
                aria-label="全选"
              />
            </th>
          )}
          <th style={{ width: 48 }}>#</th>
          <th>音乐标题</th>
          <th style={{ width: '22%' }}>歌手</th>
          <th style={{ width: '22%' }}>专辑</th>
          <th style={{ width: 72 }}>时长</th>
          <th style={{ width: 148 }}>操作</th>
        </tr>
      </thead>
      <tbody>
        {songs.map((song, idx) => {
          const isPlaying = isTrackPlaying(song, currentHash);
          const liked = isTrackLiked(song, favoriteHashes);
          const selKey = getSongSelectKey(song, idx);
          const isSelected = Boolean(selectable && selectedKeys?.has(selKey));
          return (
            <tr
              key={`${song.hash || song.id}_${idx}`}
              class={`song-row ${isPlaying ? 'playing' : ''} ${isSelected ? 'selected' : ''}`}
              onClick={selectable && onToggleSelect ? () => onToggleSelect(selKey) : undefined}
              onDblClick={() => { if (!selectable) onPlayList(songs, idx); }}
              onContextMenu={onRowContextMenu ? (e) => {
                e.preventDefault();
                onRowContextMenu(e as unknown as MouseEvent, song, idx);
              } : undefined}
            >
              {selectable && (
                <td style={{ textAlign: 'center' }} onClick={(e) => e.stopPropagation()}>
                  <input
                    type="checkbox"
                    class="batch-checkbox"
                    checked={isSelected}
                    onChange={() => onToggleSelect && onToggleSelect(selKey)}
                  />
                </td>
              )}
              <td class="tabular" style={{ color: isPlaying ? 'var(--accent)' : 'var(--text-muted)' }}>
                {isPlaying ? '▶' : String(idx + 1).padStart(2, '0')}
              </td>
              <td>
                <div class="song-title-cell">
                  <SongThumb coverUrl={song.coverUrl} localPath={song.localPath} />
                  <span
                    class="song-name"
                    title={song.title}
                    onClick={(e) => {
                      if (selectable) return;
                      e.stopPropagation();
                      onPlayList(songs, idx);
                    }}
                    style={{ cursor: 'pointer' }}
                  >
                    {song.title}
                  </span>
                  {song.source === 'netease' && <span class="tag-pill">网易云</span>}
                  {song.source === 'webdav' && <span class="tag-pill">云盘</span>}
                  {song.mvHash && onOpenMV && (
                    <span
                      class="tag-pill"
                      style={{ cursor: 'pointer' }}
                      onClick={(e) => { e.stopPropagation(); onOpenMV(song); }}
                    >MV</span>
                  )}
                </div>
              </td>
              <td style={{ color: 'var(--text-secondary)' }}>{song.artist}</td>
              <td style={{ color: 'var(--text-muted)' }}>{song.albumName || '-'}</td>
              <td class="tabular" style={{ color: 'var(--text-muted)' }}>{formatTime(song.durationMs)}</td>
              <td onClick={(e) => e.stopPropagation()}>
                <div class="row-actions">
                  <button class="icon-btn" title="播放" onClick={() => onPlayList(songs, idx)}>
                    <Icon name="play" size={14} />
                  </button>
                  <button class="icon-btn" title="下一首播放" onClick={() => onEnqueueNext(song)}>
                    <Icon name="plus" size={14} />
                  </button>
                  <button class="icon-btn" title="喜欢" onClick={() => onToggleFavorite(song)}>
                    <Icon name={liked ? 'heart-fill' : 'heart'} size={14} />
                  </button>
                  {song.source !== 'local' && song.source !== 'downloaded' && (
                    <button class="icon-btn" title="下载歌曲" onClick={() => onDownload(song)}>
                      <Icon name="download" size={14} />
                    </button>
                  )}
                  {onOpenComments && song.albumAudioId && (
                    <button class="icon-btn" title="查看评论" onClick={() => onOpenComments(song)}>
                      <Icon name="comment" size={14} />
                    </button>
                  )}
                </div>
              </td>
            </tr>
          );
        })}
      </tbody>
    </table>
  );
}
