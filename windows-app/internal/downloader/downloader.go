package downloader

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"ecellsmusic/internal/config"
	"ecellsmusic/internal/tagger"
)

type DownloadedItem struct {
	ID           string `json:"id"`
	Hash         string `json:"hash"`
	Title        string `json:"title"`
	Artist       string `json:"artist"`
	AlbumName    string `json:"albumName"`
	AlbumID      string `json:"albumId"`
	AlbumAudioID string `json:"albumAudioId"`
	CoverURL     string `json:"coverUrl"`
	Quality      string `json:"quality"`
	FilePath     string `json:"filePath"`
	FileSize     int64  `json:"fileSize"`
	DurationMs   int64  `json:"durationMs"`
	DownloadedAt int64  `json:"downloadedAt"`
	TagsEmbedded bool   `json:"tagsEmbedded"`
}

type TaskStatus struct {
	ID               string `json:"id"`
	Hash             string `json:"hash"`
	Title            string `json:"title"`
	Artist           string `json:"artist"`
	Quality          string `json:"quality"`
	RequestedQuality string `json:"requestedQuality"`
	DownloadedBytes  int64  `json:"downloadedBytes"`
	TotalBytes       int64  `json:"totalBytes"`
	SpeedBps         int64  `json:"speedBps"`
	Threads          int    `json:"threads"`
	Progress         int    `json:"progress"` // 0..100
	Status           string `json:"status"`   // queued | downloading | tagging | completed | failed | canceled
	Error            string `json:"error,omitempty"`
	CreatedAt        int64  `json:"createdAt"`
}

type MetadataFetcher func(ctx context.Context, item DownloadedItem) (cover []byte, lrc string)

type taskEntry struct {
	status TaskStatus
	cancel context.CancelFunc
}

// Manager handles concurrent audio downloads (multi-task + multi-thread HTTP Range chunking).
type Manager struct {
	mu           sync.RWMutex
	ctx          context.Context
	cancel       context.CancelFunc
	indexPath    string
	downloadDir  string
	items        []DownloadedItem
	tasks        map[string]*taskEntry
	sem          chan struct{}
	client       *http.Client
	metaFetcher  MetadataFetcher
	onTaskUpdate func(TaskStatus)
	chunkThreads int
	chunkMinSize int64
}

func NewManager(dataDir, downloadDir string, fetcher MetadataFetcher) *Manager {
	_ = os.MkdirAll(downloadDir, 0755)
	ctx, cancel := context.WithCancel(context.Background())
	m := &Manager{
		ctx:          ctx,
		cancel:       cancel,
		indexPath:    filepath.Join(dataDir, "downloads_index.json"),
		downloadDir:  downloadDir,
		tasks:        make(map[string]*taskEntry),
		sem:          make(chan struct{}, config.MaxConcurrentDLs),
		client:       &http.Client{Timeout: 8 * time.Minute},
		metaFetcher:  fetcher,
		chunkThreads: config.DownloadChunkThreads,
		chunkMinSize: config.DownloadChunkMinBytes,
	}
	m.loadIndex()
	return m
}

func (m *Manager) Close() {
	if m.cancel != nil {
		m.cancel()
	}
}

func (m *Manager) SetOnTaskUpdate(cb func(TaskStatus)) {
	m.mu.Lock()
	m.onTaskUpdate = cb
	m.mu.Unlock()
}

func (m *Manager) DownloadDir() string {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.downloadDir
}

func (m *Manager) SetDownloadDir(dir string) error {
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	testFile := filepath.Join(dir, ".write_test")
	if err := os.WriteFile(testFile, []byte("ok"), 0644); err != nil {
		return fmt.Errorf("目录不可写: %w", err)
	}
	_ = os.Remove(testFile)
	m.mu.Lock()
	m.downloadDir = dir
	m.mu.Unlock()
	return nil
}

func (m *Manager) Items() []DownloadedItem {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]DownloadedItem, 0, len(m.items))
	for _, it := range m.items {
		if _, err := os.Stat(it.FilePath); err == nil {
			out = append(out, it)
		}
	}
	return out
}

func (m *Manager) FindItem(id string) (DownloadedItem, bool) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	for _, it := range m.items {
		if it.ID == id || it.Hash == id {
			return it, true
		}
	}
	return DownloadedItem{}, false
}

func (m *Manager) ActiveTasks() []TaskStatus {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]TaskStatus, 0, len(m.tasks))
	for _, te := range m.tasks {
		out = append(out, te.status)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].CreatedAt != out[j].CreatedAt {
			return out[i].CreatedAt > out[j].CreatedAt
		}
		return out[i].ID < out[j].ID
	})
	return out
}

func (m *Manager) CancelTask(id string) bool {
	m.mu.Lock()
	te, ok := m.tasks[id]
	if !ok {
		m.mu.Unlock()
		return false
	}
	cancelFn := te.cancel
	te.status.Status = "canceled"
	te.status.SpeedBps = 0
	te.status.Error = ""
	cp := te.status
	delete(m.tasks, id)
	m.mu.Unlock()

	if cancelFn != nil {
		cancelFn()
	}
	m.emitTask(cp)
	return true
}

func (m *Manager) loadIndex() {
	raw, err := os.ReadFile(m.indexPath)
	if err == nil {
		_ = json.Unmarshal(raw, &m.items)
	}
}

func (m *Manager) saveIndexLocked() {
	raw, err := json.MarshalIndent(m.items, "", "  ")
	if err != nil {
		return
	}
	tmp := m.indexPath + ".tmp"
	if os.WriteFile(tmp, raw, 0644) == nil {
		_ = os.Rename(tmp, m.indexPath)
	}
}

func sanitizeFilename(name string) string {
	replacer := strings.NewReplacer(`<`, "_", `>`, "_", `:`, "_", `"`, "_", `/`, "_", `\`, "_", `|`, "_", `?`, "_", `*`, "_")
	s := replacer.Replace(name)
	var b strings.Builder
	for _, r := range s {
		if r >= 32 {
			b.WriteRune(r)
		}
	}
	s = strings.TrimRight(strings.TrimSpace(b.String()), ". ")
	if s == "" {
		return "unknown"
	}
	upper := strings.ToUpper(s)
	switch upper {
	case "CON", "PRN", "AUX", "NUL",
		"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
		"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9":
		s = "_" + s
	}
	if rs := []rune(s); len(rs) > 120 {
		s = string(rs[:120])
	}
	return s
}

func (m *Manager) emitTask(t TaskStatus) {
	m.mu.RLock()
	cb := m.onTaskUpdate
	m.mu.RUnlock()
	if cb != nil {
		cb(t)
	}
}

// EnqueueDownload schedules a song download with multi-thread chunking and automatic tag embedding.
func (m *Manager) EnqueueDownload(item DownloadedItem, requestedQuality, audioURL string, headers map[string]string) TaskStatus {
	id := item.Hash
	if id == "" {
		id = fmt.Sprintf("dl_%d", time.Now().UnixNano())
	}
	item.ID = id
	if requestedQuality == "" {
		requestedQuality = item.Quality
	}

	m.mu.Lock()
	if existing, ok := m.tasks[id]; ok && (existing.status.Status == "queued" || existing.status.Status == "downloading" || existing.status.Status == "tagging") {
		cp := existing.status
		m.mu.Unlock()
		return cp
	}
	if len(m.tasks) > 100 {
		for k, v := range m.tasks {
			if v.status.Status == "completed" || v.status.Status == "failed" || v.status.Status == "canceled" {
				delete(m.tasks, k)
			}
		}
	}
	taskCtx, taskCancel := context.WithCancel(m.ctx)
	st := TaskStatus{
		ID:               id,
		Hash:             item.Hash,
		Title:            item.Title,
		Artist:           item.Artist,
		Quality:          item.Quality,
		RequestedQuality: requestedQuality,
		Progress:         0,
		Status:           "queued",
		Threads:          1,
		CreatedAt:        time.Now().UnixMilli(),
	}
	m.tasks[id] = &taskEntry{status: st, cancel: taskCancel}
	m.mu.Unlock()
	m.emitTask(st)

	go m.runDownload(taskCtx, item, audioURL, headers)
	return st
}

func (m *Manager) applyRequestHeaders(req *http.Request, audioURL string, headers map[string]string) {
	if strings.Contains(strings.ToLower(audioURL), "kugou") {
		req.Header.Set("User-Agent", config.KugouUserAgent)
	} else {
		req.Header.Set("User-Agent", config.NetEaseUA)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
}

func (m *Manager) probeRangeSupport(ctx context.Context, audioURL string, headers map[string]string) (total int64, supportsRange bool) {
	probeCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()

	// 1. Try HEAD first
	if req, err := http.NewRequestWithContext(probeCtx, "HEAD", audioURL, nil); err == nil {
		m.applyRequestHeaders(req, audioURL, headers)
		if resp, err := m.client.Do(req); err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode >= 200 && resp.StatusCode < 300 {
				cl := resp.ContentLength
				ar := strings.ToLower(resp.Header.Get("Accept-Ranges"))
				if cl > 0 && strings.Contains(ar, "bytes") {
					return cl, true
				}
				if cl > 0 {
					total = cl
				}
			}
		}
	}

	// 2. Fallback to lightweight 1-byte Range GET probe
	if req, err := http.NewRequestWithContext(probeCtx, "GET", audioURL, nil); err == nil {
		m.applyRequestHeaders(req, audioURL, headers)
		req.Header.Set("Range", "bytes=0-0")
		if resp, err := m.client.Do(req); err == nil {
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64))
			_ = resp.Body.Close()
			if resp.StatusCode == http.StatusPartialContent {
				if cr := resp.Header.Get("Content-Range"); cr != "" {
					if slash := strings.LastIndexByte(cr, '/'); slash >= 0 {
						if sz, perr := strconv.ParseInt(strings.TrimSpace(cr[slash+1:]), 10, 64); perr == nil && sz > 0 {
							return sz, true
						}
					}
				}
			}
		}
	}
	return total, false
}

func (m *Manager) runDownload(taskCtx context.Context, item DownloadedItem, audioURL string, headers map[string]string) {
	select {
	case m.sem <- struct{}{}:
	case <-taskCtx.Done():
		return
	}
	defer func() { <-m.sem }()

	update := func(fn func(st *TaskStatus)) {
		m.mu.Lock()
		te := m.tasks[item.ID]
		if te != nil {
			fn(&te.status)
			cp := te.status
			m.mu.Unlock()
			m.emitTask(cp)
			return
		}
		m.mu.Unlock()
	}

	update(func(st *TaskStatus) {
		st.Status = "downloading"
		st.Progress = 1
		st.Error = ""
	})

	ext := ".mp3"
	cleanU := audioURL
	if q := strings.IndexByte(cleanU, '?'); q >= 0 {
		cleanU = cleanU[:q]
	}
	switch strings.ToLower(filepath.Ext(cleanU)) {
	case ".flac", ".wav", ".ogg", ".m4a", ".aac":
		ext = strings.ToLower(filepath.Ext(cleanU))
	}
	qLower := strings.ToLower(item.Quality)
	if strings.Contains(qLower, "flac") || qLower == "high" || qLower == "hires" || qLower == "lossless" {
		ext = ".flac"
	}

	dir := m.DownloadDir()
	_ = os.MkdirAll(dir, 0755)
	fileName := sanitizeFilename(item.Artist+" - "+item.Title) + ext
	target := filepath.Join(dir, fileName)
	tmp := target + ".downloading"

	totalSize, canRange := m.probeRangeSupport(taskCtx, audioURL, headers)
	if taskCtx.Err() != nil {
		return
	}

	var written int64
	var dlErr error
	threads := m.chunkThreads
	if threads < 1 {
		threads = 1
	}

	if canRange && totalSize >= m.chunkMinSize && threads > 1 {
		update(func(st *TaskStatus) {
			st.TotalBytes = totalSize
			st.Threads = threads
		})
		written, dlErr = m.downloadChunked(taskCtx, tmp, audioURL, headers, totalSize, threads, update)
	} else {
		update(func(st *TaskStatus) {
			if totalSize > 0 {
				st.TotalBytes = totalSize
			}
			st.Threads = 1
		})
		written, dlErr = m.downloadSingle(taskCtx, tmp, audioURL, headers, update)
	}

	if dlErr != nil {
		_ = os.Remove(tmp)
		if errors.Is(dlErr, context.Canceled) || taskCtx.Err() != nil {
			return
		}
		update(func(st *TaskStatus) {
			st.Status = "failed"
			st.SpeedBps = 0
			st.Error = dlErr.Error()
		})
		return
	}

	if err := os.Rename(tmp, target); err != nil {
		_ = os.Remove(tmp)
		update(func(st *TaskStatus) {
			st.Status = "failed"
			st.SpeedBps = 0
			st.Error = err.Error()
		})
		return
	}

	item.FilePath = target
	item.FileSize = written
	item.DownloadedAt = time.Now().UnixMilli()

	// Embed basic metadata & companion files silently
	update(func(st *TaskStatus) {
		st.Status = "tagging"
		st.Progress = 95
		st.SpeedBps = 0
		st.DownloadedBytes = written
		if st.TotalBytes < written {
			st.TotalBytes = written
		}
	})
	if m.metaFetcher != nil {
		metaCtx, cancel := context.WithTimeout(taskCtx, 20*time.Second)
		cover, lrc := m.metaFetcher(metaCtx, item)
		cancel()
		if taskCtx.Err() == nil {
			err := tagger.EmbedAndWriteCompanions(target, tagger.TrackMetadata{
				Title:      item.Title,
				Artist:     item.Artist,
				Album:      item.AlbumName,
				Lyrics:     lrc,
				CoverBytes: cover,
			}, true, true)
			if err == nil {
				item.TagsEmbedded = true
			}
		}
	}

	m.mu.Lock()
	replaced := false
	for i := range m.items {
		if m.items[i].Hash == item.Hash || m.items[i].FilePath == item.FilePath {
			m.items[i] = item
			replaced = true
			break
		}
	}
	if !replaced {
		m.items = append([]DownloadedItem{item}, m.items...)
	}
	m.saveIndexLocked()
	m.mu.Unlock()

	update(func(st *TaskStatus) {
		st.Status = "completed"
		st.Progress = 100
		st.SpeedBps = 0
		st.DownloadedBytes = written
		if st.TotalBytes < written {
			st.TotalBytes = written
		}
	})
}

func (m *Manager) downloadChunked(
	ctx context.Context,
	tmpPath string,
	audioURL string,
	headers map[string]string,
	total int64,
	threads int,
	update func(func(*TaskStatus)),
) (int64, error) {
	f, err := os.OpenFile(tmpPath, os.O_CREATE|os.O_RDWR|os.O_TRUNC, 0644)
	if err != nil {
		return 0, err
	}
	if err := f.Truncate(total); err != nil {
		_ = f.Close()
		return 0, err
	}

	chunkCtx, cancelChunks := context.WithCancel(ctx)
	defer cancelChunks()

	var downloaded atomic.Int64
	doneTick := make(chan struct{})
	go func() {
		ticker := time.NewTicker(200 * time.Millisecond)
		defer ticker.Stop()
		var lastBytes int64
		lastTime := time.Now()
		for {
			select {
			case <-doneTick:
				return
			case <-chunkCtx.Done():
				return
			case now := <-ticker.C:
				cur := downloaded.Load()
				dt := now.Sub(lastTime).Seconds()
				var bps int64
				if dt > 0 {
					bps = int64(float64(cur-lastBytes) / dt)
					if bps < 0 {
						bps = 0
					}
				}
				lastBytes = cur
				lastTime = now
				pct := int(cur * 92 / total)
				if pct < 1 {
					pct = 1
				}
				if pct > 92 {
					pct = 92
				}
				update(func(st *TaskStatus) {
					st.DownloadedBytes = cur
					st.TotalBytes = total
					st.SpeedBps = bps
					st.Progress = pct
				})
			}
		}
	}()

	chunkSize := total / int64(threads)
	var wg sync.WaitGroup
	var firstErr error
	var errOnce sync.Once
	setErr := func(e error) {
		errOnce.Do(func() {
			firstErr = e
			cancelChunks()
		})
	}

	for i := 0; i < threads; i++ {
		start := int64(i) * chunkSize
		end := start + chunkSize - 1
		if i == threads-1 {
			end = total - 1
		}
		wg.Add(1)
		go func(startOff, endOff int64) {
			defer wg.Done()
			expected := endOff - startOff + 1
			var lastAttemptErr error
			for attempt := 0; attempt < 3; attempt++ {
				if chunkCtx.Err() != nil {
					return
				}
				var chunkWritten int64
				err := m.fetchChunk(chunkCtx, f, audioURL, headers, startOff, endOff, func(n int64) {
					chunkWritten += n
					downloaded.Add(n)
				})
				if err == nil && chunkWritten == expected {
					return
				}
				if chunkWritten > 0 {
					downloaded.Add(-chunkWritten)
				}
				if err != nil {
					lastAttemptErr = err
				} else {
					lastAttemptErr = fmt.Errorf("分片长度不完整 (%d/%d)", chunkWritten, expected)
				}
				if errors.Is(lastAttemptErr, context.Canceled) {
					return
				}
				select {
				case <-time.After(time.Duration(attempt+1) * 300 * time.Millisecond):
				case <-chunkCtx.Done():
					return
				}
			}
			setErr(lastAttemptErr)
		}(start, end)
	}

	wg.Wait()
	close(doneTick)
	_ = f.Close()

	if firstErr != nil {
		return 0, firstErr
	}
	if ctx.Err() != nil {
		return 0, ctx.Err()
	}
	return total, nil
}

func (m *Manager) fetchChunk(
	ctx context.Context,
	f *os.File,
	audioURL string,
	headers map[string]string,
	startOff, endOff int64,
	onBytes func(int64),
) error {
	req, err := http.NewRequestWithContext(ctx, "GET", audioURL, nil)
	if err != nil {
		return err
	}
	m.applyRequestHeaders(req, audioURL, headers)
	req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", startOff, endOff))

	resp, err := m.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusPartialContent {
		return fmt.Errorf("HTTP %d (expected 206)", resp.StatusCode)
	}

	buf := make([]byte, 32*1024)
	offset := startOff
	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := f.WriteAt(buf[:n], offset); werr != nil {
				return werr
			}
			offset += int64(n)
			onBytes(int64(n))
		}
		if rerr != nil {
			if rerr == io.EOF {
				break
			}
			return rerr
		}
	}
	return nil
}

func (m *Manager) downloadSingle(
	ctx context.Context,
	tmpPath string,
	audioURL string,
	headers map[string]string,
	update func(func(*TaskStatus)),
) (int64, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", audioURL, nil)
	if err != nil {
		return 0, err
	}
	m.applyRequestHeaders(req, audioURL, headers)

	resp, err := m.client.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return 0, fmt.Errorf("HTTP %d", resp.StatusCode)
	}

	f, err := os.Create(tmpPath)
	if err != nil {
		return 0, err
	}

	total := resp.ContentLength
	var written int64
	var lastBytes int64
	lastTick := time.Now()
	buf := make([]byte, 32*1024)
	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := f.Write(buf[:n]); werr != nil {
				_ = f.Close()
				return 0, werr
			}
			written += int64(n)
			now := time.Now()
			if dt := now.Sub(lastTick).Seconds(); dt >= 0.2 {
				bps := int64(float64(written-lastBytes) / dt)
				if bps < 0 {
					bps = 0
				}
				lastBytes = written
				lastTick = now
				pct := 1
				if total > 0 {
					pct = int(written * 92 / total)
					if pct < 1 {
						pct = 1
					}
					if pct > 92 {
						pct = 92
					}
				}
				update(func(st *TaskStatus) {
					st.DownloadedBytes = written
					if total > 0 {
						st.TotalBytes = total
					}
					st.SpeedBps = bps
					st.Progress = pct
				})
			}
		}
		if rerr != nil {
			if rerr == io.EOF {
				break
			}
			_ = f.Close()
			return 0, rerr
		}
	}
	_ = f.Close()
	return written, nil
}

// DeleteDownloaded removes audio file AND linked companion .lrc/.jpg/.png files.
func (m *Manager) DeleteDownloaded(id string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	idx := -1
	for i, it := range m.items {
		if it.ID == id || it.Hash == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return nil
	}
	audioPath := m.items[idx].FilePath
	_ = os.Remove(audioPath)
	for _, cp := range tagger.CompanionPaths(audioPath) {
		_ = os.Remove(cp)
	}
	m.items = append(m.items[:idx], m.items[idx+1:]...)
	m.saveIndexLocked()
	return nil
}

// EnforceDirLRU trims a cache directory (such as play cache or image cache) down to maxBytes.
func EnforceDirLRU(dir string, maxBytes int64) (int64, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return 0, err
	}
	type fileRec struct {
		path  string
		size  int64
		mtime time.Time
	}
	var recs []fileRec
	var total int64
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		recs = append(recs, fileRec{
			path:  filepath.Join(dir, e.Name()),
			size:  info.Size(),
			mtime: info.ModTime(),
		})
		total += info.Size()
	}
	if total <= maxBytes {
		return total, nil
	}
	sort.Slice(recs, func(i, j int) bool { return recs[i].mtime.Before(recs[j].mtime) })
	for _, r := range recs {
		if total <= maxBytes {
			break
		}
		if os.Remove(r.path) == nil {
			total -= r.size
		}
	}
	return total, nil
}
