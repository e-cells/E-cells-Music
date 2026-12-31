package server

import (
	"context"
	"crypto/subtle"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime/debug"
	"strconv"
	"strings"
	"sync"
	"time"

	"ecellsmusic/internal/audio"
	"ecellsmusic/internal/config"
	"ecellsmusic/internal/covercache"
	"ecellsmusic/internal/downloader"
	"ecellsmusic/internal/identify"
	"ecellsmusic/internal/localmedia"
	"ecellsmusic/internal/services"
	"ecellsmusic/internal/storage"
	"ecellsmusic/internal/tagger"
	"ecellsmusic/internal/updater"
	"ecellsmusic/internal/webdav"
	"ecellsmusic/internal/win32"
)

//go:embed all:dist
var embeddedFrontend embed.FS

type sseClient struct {
	ch chan []byte
}

// AppServer binds all Go core subsystems to a local loopback HTTP + SSE API and embeds the frontend.
type AppServer struct {
	paths      *config.AppPaths
	token      string
	engine     *services.Engine
	player     *audio.Player
	store      *storage.Store
	covers     *covercache.Cache
	dlMgr      *downloader.Manager
	capturer   *identify.Capturer
	lyricsWin  *win32.LyricsOverlay
	mainWin    *win32.MainWindow

	mu            sync.RWMutex
	sseClients    map[*sseClient]struct{}
	currentLyrics []services.LyricLine
	// currentLyricsKey 标识 currentLyrics 归属的曲目（见 trackLyricsKey），换曲时据此判断是否需要清空旧词。
	currentLyricsKey string
	lyricGen         uint64
	scanGen       uint64
	lastSnapSave  time.Time
	localSongs    []localmedia.LocalSong
	webdavClient  *webdav.Client
	scanCancel    context.CancelFunc

	safeProxyClient  *http.Client
	safeStreamClient *http.Client
	listener         net.Listener
	httpSrv          *http.Server
}

func isDisallowedIP(ip net.IP) bool {
	return ip == nil || ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified()
}

func newSafeExternalHTTPClient(timeout time.Duration) *http.Client {
	dialer := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}
	tr := &http.Transport{
		ResponseHeaderTimeout: 15 * time.Second,
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(addr)
			if err != nil {
				return nil, err
			}
			ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
			if err != nil || len(ips) == 0 {
				return nil, errors.New("failed to resolve host")
			}
			for _, ipAddr := range ips {
				if isDisallowedIP(ipAddr.IP) {
					return nil, errors.New("blocked private or loopback address")
				}
			}
			return dialer.DialContext(ctx, network, net.JoinHostPort(ips[0].IP.String(), port))
		},
	}
	return &http.Client{
		Transport: tr,
		Timeout:   timeout,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 6 {
				return errors.New("too many redirects")
			}
			if req.URL.Scheme != "http" && req.URL.Scheme != "https" {
				return errors.New("unsupported redirect scheme")
			}
			return nil
		},
	}
}

func sanitizeSettings(st storage.AppSettings) storage.AppSettings {
	st.WebDAV.Password = ""
	return st
}

func NewAppServer(
	paths *config.AppPaths,
	token string,
	engine *services.Engine,
	store *storage.Store,
	covers *covercache.Cache,
	lyricsWin *win32.LyricsOverlay,
) *AppServer {
	s := &AppServer{
		paths:           paths,
		token:           token,
		engine:          engine,
		store:           store,
		covers:          covers,
		capturer:        identify.NewCapturer(),
		lyricsWin:       lyricsWin,
		sseClients:       make(map[*sseClient]struct{}),
		safeProxyClient:  newSafeExternalHTTPClient(30 * time.Second),
		safeStreamClient: newSafeExternalHTTPClient(0),
	}

	st := store.Settings()
	if st.WebDAV.ServerURL != "" {
		s.webdavClient = webdav.NewClient(st.WebDAV)
	}

	s.player = audio.NewPlayer(paths.PlayCacheDir, s.resolvePlayableTrack)
	s.player.UpdateEffects(st.Effects)
	s.player.SetQuality(st.AudioQuality)
	s.player.SetCallbacks(
		func(ps audio.PlayerState) {
			s.broadcast("player_state", ps)
			s.mu.Lock()
			s.lastSnapSave = time.Now()
			s.mu.Unlock()
			s.store.SavePlaybackSnapshot(ps.Queue, ps.CurrentIndex, ps.PositionMs, ps.Mode)
		},
		func(posMs, durMs int64, playing bool) {
			s.broadcast("player_progress", map[string]interface{}{
				"positionMs": posMs,
				"durationMs": durMs,
				"playing":    playing,
			})
			s.syncDesktopLyrics(posMs)
			s.mu.Lock()
			shouldSave := time.Since(s.lastSnapSave) >= 5*time.Second
			if shouldSave {
				s.lastSnapSave = time.Now()
			}
			s.mu.Unlock()
			if shouldSave {
				ps := s.player.State()
				s.store.SavePlaybackSnapshot(ps.Queue, ps.CurrentIndex, posMs, ps.Mode)
			}
		},
		func(t audio.Track) {
			s.store.RecordPlay(t)
			s.mu.Lock()
			s.lyricGen++
			gen := s.lyricGen
			s.mu.Unlock()
			s.resetLyricsForTrack(t)
			go s.enrichTrackAndLyrics(t, gen)
			go s.loadClimaxForTrack(t)
		},
		func(t audio.Track, listenedMs int64) {
			s.store.AddListenTime(listenedMs)
			if s.engine.SessionSnapshot().IsLoggedIn() {
				go func() {
					ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
					defer cancel()
					_, _ = s.engine.Request(ctx, "POST", "/listen/timeadd", nil, nil)
				}()
			}
		},
	)

	// Restore saved queue, track, progress & play mode (without auto-playing)
	if q, idx, posMs, mode := store.SavedPlaybackSnapshot(); len(q) > 0 || mode != "" {
		s.player.RestoreQueue(q, idx, posMs, mode)
		if stSnap := s.player.State(); stSnap.CurrentTrack != nil {
			s.mu.Lock()
			s.lyricGen++
			gen := s.lyricGen
			s.mu.Unlock()
			go s.enrichTrackAndLyrics(*stSnap.CurrentTrack, gen)
		}
	}

	s.dlMgr = downloader.NewManager(paths.DataDir, st.DownloadDir, s.fetchMetadataForDownload)
	s.dlMgr.SetOnTaskUpdate(func(ts downloader.TaskStatus) {
		s.broadcast("download_task", ts)
	})

	// Background auto-claim concept daily VIP if logged in & enabled
	go s.maybeAutoClaimVIP()
	return s
}

func (s *AppServer) SetMainWindow(mw *win32.MainWindow) {
	s.mainWin = mw
}

func (s *AppServer) BroadcastWindowState(maximized bool) {
	s.broadcast("window_state", map[string]interface{}{"maximized": maximized})
}

func (s *AppServer) Player() *audio.Player {
	return s.player
}

func (s *AppServer) Start() (string, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", err
	}
	s.listener = ln
	mux := http.NewServeMux()
	s.registerRoutes(mux)
	s.httpSrv = &http.Server{
		Handler:           s.corsAndAuth(mux),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}
	go func() { _ = s.httpSrv.Serve(ln) }()
	addr := fmt.Sprintf("http://%s/?token=%s", ln.Addr().String(), s.token)
	return addr, nil
}

func (s *AppServer) Shutdown() {
	s.mu.Lock()
	if s.scanCancel != nil {
		s.scanCancel()
		s.scanCancel = nil
	}
	s.mu.Unlock()
	if s.dlMgr != nil {
		s.dlMgr.Close()
	}
	st := s.player.State()
	s.store.SavePlaybackSnapshot(st.Queue, st.CurrentIndex, st.PositionMs, st.Mode)
	s.capturer.Stop()
	s.player.Close()
	if s.lyricsWin != nil {
		s.lyricsWin.Close()
	}
	if s.httpSrv != nil {
		_ = s.httpSrv.Close()
	}
}

func (s *AppServer) ToggleDesktopLyrics() {
	if s.lyricsWin == nil {
		return
	}
	st := s.store.UpdateSettings(func(cfg *storage.AppSettings) {
		cfg.DesktopLyrics.Enabled = !cfg.DesktopLyrics.Enabled
	})
	s.applyLyricsStyle(st.DesktopLyrics)
	s.broadcast("settings", sanitizeSettings(st))
}

func (s *AppServer) ToggleDesktopLyricsLock() {
	if s.lyricsWin == nil {
		return
	}
	st := s.store.UpdateSettings(func(cfg *storage.AppSettings) {
		cfg.DesktopLyrics.Locked = !cfg.DesktopLyrics.Locked
	})
	s.applyLyricsStyle(st.DesktopLyrics)
	s.broadcast("settings", sanitizeSettings(st))
}

func (s *AppServer) applyLyricsStyle(dl storage.DesktopLyricsSettings) {
	if s.lyricsWin == nil {
		return
	}
	s.lyricsWin.UpdateStyle(win32.LyricsStyle{
		Enabled:       dl.Enabled,
		Locked:        dl.Locked,
		DualLine:      dl.DualLine,
		FontSize:      dl.FontSize,
		FontFamily:    dl.FontFamily,
		ActiveColor:   dl.ActiveColor,
		InactiveColor: dl.InactiveColor,
		OutlineColor:  dl.OutlineColor,
		Opacity:       dl.Opacity,
	})
}

func (s *AppServer) syncDesktopLyrics(posMs int64) {
	if s.lyricsWin == nil {
		return
	}
	offset := s.store.Settings().LyricOffsetMs
	adj := posMs + offset
	s.mu.RLock()
	lines := s.currentLyrics
	s.mu.RUnlock()
	if len(lines) == 0 {
		return
	}
	idx := -1
	for i := range lines {
		if adj >= lines[i].TimeMs {
			idx = i
		} else {
			break
		}
	}
	if idx < 0 {
		s.lyricsWin.SetLyrics(lines[0].Text, lines[0].Translation, 0)
		return
	}
	cur := lines[idx]
	prog := 0.0
	if len(cur.Words) > 0 {
		totalChars := float64(len([]rune(cur.Text)))
		if totalChars > 0 {
			doneChars := 0.0
			for _, w := range cur.Words {
				wlen := float64(len([]rune(w.Text)))
				if adj >= w.TimeMs+w.DurationMs {
					doneChars += wlen
				} else if adj > w.TimeMs && w.DurationMs > 0 {
					doneChars += wlen * float64(adj-w.TimeMs) / float64(w.DurationMs)
					break
				} else {
					break
				}
			}
			prog = doneChars / totalChars
		}
	} else if cur.DurationMs > 0 {
		prog = float64(adj-cur.TimeMs) / float64(cur.DurationMs)
	}
	sub := cur.Translation
	if sub == "" && idx+1 < len(lines) {
		sub = lines[idx+1].Text
	}
	s.lyricsWin.SetLyrics(cur.Text, sub, prog)
}

func (s *AppServer) broadcast(event string, payload interface{}) {
	raw, err := json.Marshal(map[string]interface{}{"event": event, "data": payload})
	if err != nil {
		return
	}
	frame := append([]byte("data: "), raw...)
	frame = append(frame, '\n', '\n')

	s.mu.RLock()
	for c := range s.sseClients {
		select {
		case c.ch <- frame:
		default:
		}
	}
	s.mu.RUnlock()
}

// trackLyricsKey 标识一组歌词归属的曲目：hash 优先，本地/WebDAV 曲目退回 ID。
func trackLyricsKey(t audio.Track) string {
	if t.Hash != "" {
		return t.Hash
	}
	return t.ID
}

// resetLyricsForTrack 在换曲时清空上一首的歌词：新词到达前，客户端不得继续把旧词挂在
// 新曲下（高亮会按新曲进度错位计算），桌面歌词先切到新曲标题。同一曲目续播/重播不清空，
// 避免歌词闪断。
func (s *AppServer) resetLyricsForTrack(t audio.Track) {
	key := trackLyricsKey(t)
	s.mu.Lock()
	if s.currentLyricsKey == key {
		s.mu.Unlock()
		return
	}
	s.currentLyrics = nil
	s.currentLyricsKey = key
	s.mu.Unlock()
	s.broadcast("lyrics", map[string]interface{}{
		"hash": t.Hash, "lines": []services.LyricLine{}, "loading": true,
	})
	if s.lyricsWin != nil {
		s.lyricsWin.SetLyrics(t.Title+" - "+t.Artist, "", 0)
	}
}

func (s *AppServer) resolvePlayableTrack(ctx context.Context, t audio.Track, quality string) (string, map[string]string, error) {
	// 1. Local or Downloaded file
	if t.LocalPath != "" {
		if _, err := os.Stat(t.LocalPath); err == nil {
			return t.LocalPath, nil, nil
		}
	}
	// Check downloaded index for cached offline file
	for _, dl := range s.dlMgr.Items() {
		if dl.Hash != "" && dl.Hash == t.Hash {
			if _, err := os.Stat(dl.FilePath); err == nil {
				return dl.FilePath, nil, nil
			}
		}
	}
	if ctx == nil {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
	}

	// 2. WebDAV private cloud
	if t.Source == "webdav" || t.WebDavPath != "" {
		s.mu.RLock()
		wc := s.webdavClient
		s.mu.RUnlock()
		if wc == nil {
			return "", nil, fmt.Errorf("未配置 WebDAV 服务器")
		}
		if !wc.CheckFileExists(ctx, t.WebDavPath) {
			return "", nil, fmt.Errorf("云端文件已移动或删除，已跳过播放")
		}
		hdrs := map[string]string{}
		for k, v := range wc.Config().AuthHeaders() {
			hdrs[k] = v
		}
		if wc.Config().AllowSelfSignedCert {
			hdrs["X-ECells-Insecure"] = "1"
		}
		return wc.BuildFileURL(t.WebDavPath), hdrs, nil
	}

	// 3. NetEase source
	if t.Source == "netease" || strings.HasPrefix(t.Hash, "netease_") {
		u, err := s.engine.GetNetEaseSongURL(ctx, t.Hash, "exhigh")
		if err != nil {
			return "", nil, err
		}
		return u, map[string]string{"Referer": config.NetEaseReferer, "User-Agent": config.NetEaseUA}, nil
	}

	// 4. KuGou Cloud Drive
	if t.Source == "cloud" {
		res, err := s.engine.Request(ctx, "GET", "/user/cloud/url", map[string]string{
			"hash": t.Hash, "album_audio_id": t.AlbumAudioID, "audio_id": t.AlbumAudioID, "name": t.Title,
		}, nil)
		if err != nil {
			return "", nil, err
		}
		if m, ok := res.(map[string]interface{}); ok {
			if u := extractFirstURLString(m); u != "" {
				return u, map[string]string{"User-Agent": config.KugouUserAgent}, nil
			}
		}
		return "", nil, fmt.Errorf("云盘歌曲链接获取失败")
	}

	// 5. KuGou online with smart quality fallback (flac -> 320 -> 128 -> free_part)
	qualities := []string{quality, "320", "128"}
	seen := map[string]bool{}
	for _, q := range qualities {
		if q == "" || seen[q] {
			continue
		}
		seen[q] = true
		res, err := s.engine.Request(ctx, "GET", "/song/url", map[string]string{
			"hash": t.Hash, "quality": q, "album_id": t.AlbumID, "album_audio_id": t.AlbumAudioID, "free_part": "false",
		}, nil)
		if err == nil {
			if m, ok := res.(map[string]interface{}); ok {
				if u := extractFirstURLString(m); u != "" {
					return u, map[string]string{"User-Agent": config.KugouUserAgent}, nil
				}
			}
		}
	}
	// Free preview fallback
	res, err := s.engine.Request(ctx, "GET", "/song/url", map[string]string{
		"hash": t.Hash, "quality": "128", "album_id": t.AlbumID, "album_audio_id": t.AlbumAudioID, "free_part": "true",
	}, nil)
	if err == nil {
		if m, ok := res.(map[string]interface{}); ok {
			if u := extractFirstURLString(m); u != "" {
				return u, map[string]string{"User-Agent": config.KugouUserAgent}, nil
			}
		}
	}
	return "", nil, fmt.Errorf("该歌曲暂无法获取播放地址（可能需要登录 VIP 或切换音源）")
}

func kugouDownloadQualityChain(requested string) []string {
	ladder := []string{"high", "flac", "320", "128"}
	req := strings.ToLower(strings.TrimSpace(requested))
	if req == "" || req == "hires" || req == "max" {
		req = "high"
	} else if req == "lossless" || req == "sq" {
		req = "flac"
	} else if req == "hq" || req == "exhigh" {
		req = "320"
	} else if req == "standard" {
		req = "128"
	}
	for i, q := range ladder {
		if q == req {
			return ladder[i:]
		}
	}
	return ladder
}

func neteaseDownloadQualityChain(requested string) []string {
	ladder := []string{"hires", "lossless", "exhigh", "higher", "standard"}
	req := strings.ToLower(strings.TrimSpace(requested))
	switch req {
	case "", "high", "hires", "max":
		req = "hires"
	case "flac", "lossless", "sq":
		req = "lossless"
	case "320", "hq", "exhigh":
		req = "exhigh"
	case "higher":
		req = "higher"
	case "128", "standard":
		req = "standard"
	}
	for i, q := range ladder {
		if q == req {
			return ladder[i:]
		}
	}
	return ladder
}

func (s *AppServer) resolveDownloadTrack(ctx context.Context, t audio.Track, requestedQuality string) (string, map[string]string, string, error) {
	if t.LocalPath != "" {
		if _, err := os.Stat(t.LocalPath); err == nil {
			return t.LocalPath, nil, "local", nil
		}
	}
	for _, dl := range s.dlMgr.Items() {
		if dl.Hash != "" && dl.Hash == t.Hash {
			if _, err := os.Stat(dl.FilePath); err == nil {
				return dl.FilePath, nil, dl.Quality, nil
			}
		}
	}
	if ctx == nil {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
	}

	// WebDAV private cloud
	if t.Source == "webdav" || t.WebDavPath != "" {
		s.mu.RLock()
		wc := s.webdavClient
		s.mu.RUnlock()
		if wc == nil {
			return "", nil, "", fmt.Errorf("未配置 WebDAV 服务器")
		}
		if !wc.CheckFileExists(ctx, t.WebDavPath) {
			return "", nil, "", fmt.Errorf("云端文件已移动或删除")
		}
		hdrs := map[string]string{}
		for k, v := range wc.Config().AuthHeaders() {
			hdrs[k] = v
		}
		if wc.Config().AllowSelfSignedCert {
			hdrs["X-ECells-Insecure"] = "1"
		}
		return wc.BuildFileURL(t.WebDavPath), hdrs, "original", nil
	}

	// NetEase source with quality downgrade ladder
	if t.Source == "netease" || strings.HasPrefix(t.Hash, "netease_") {
		hdrs := map[string]string{"Referer": config.NetEaseReferer, "User-Agent": config.NetEaseUA}
		for _, lvl := range neteaseDownloadQualityChain(requestedQuality) {
			if u, err := s.engine.GetNetEaseSongURLStrict(ctx, t.Hash, lvl); err == nil && u != "" {
				return u, hdrs, lvl, nil
			}
		}
		if u, err := s.engine.GetNetEaseSongURL(ctx, t.Hash, "standard"); err == nil && u != "" {
			return u, hdrs, "standard", nil
		}
		return "", nil, "", fmt.Errorf("该网易云歌曲暂无法获取下载链接")
	}

	// KuGou Cloud Drive
	if t.Source == "cloud" {
		res, err := s.engine.Request(ctx, "GET", "/user/cloud/url", map[string]string{
			"hash": t.Hash, "album_audio_id": t.AlbumAudioID, "audio_id": t.AlbumAudioID, "name": t.Title,
		}, nil)
		if err != nil {
			return "", nil, "", err
		}
		if m, ok := res.(map[string]interface{}); ok {
			if u := extractFirstURLString(m); u != "" {
				return u, map[string]string{"User-Agent": config.KugouUserAgent}, "original", nil
			}
		}
		return "", nil, "", fmt.Errorf("云盘歌曲链接获取失败")
	}

	// KuGou online with strict quality downgrade ladder (high -> flac -> 320 -> 128, no 60s preview)
	for _, q := range kugouDownloadQualityChain(requestedQuality) {
		res, err := s.engine.Request(ctx, "GET", "/song/url", map[string]string{
			"hash": t.Hash, "quality": q, "album_id": t.AlbumID, "album_audio_id": t.AlbumAudioID, "free_part": "false",
		}, nil)
		if err == nil {
			if m, ok := res.(map[string]interface{}); ok {
				if u := extractFirstURLString(m); u != "" {
					return u, map[string]string{"User-Agent": config.KugouUserAgent}, q, nil
				}
			}
		}
	}
	return "", nil, "", fmt.Errorf("该歌曲暂无法获取完整下载链接（可能需要登录 VIP 或切换音源）")
}

func extractFirstURLString(m map[string]interface{}) string {
	if arr, ok := m["url"].([]interface{}); ok {
		for _, v := range arr {
			if s, ok := v.(string); ok && strings.HasPrefix(s, "http") {
				return s
			}
		}
	}
	if s, ok := m["url"].(string); ok && strings.HasPrefix(s, "http") {
		return s
	}
	if s, ok := m["backup_url"].(string); ok && strings.HasPrefix(s, "http") {
		return s
	}
	if arr, ok := m["backupUrl"].([]interface{}); ok {
		for _, v := range arr {
			if s, ok := v.(string); ok && strings.HasPrefix(s, "http") {
				return s
			}
		}
	}
	return ""
}

func isHexHash32(s string) bool {
	if len(s) != 32 {
		return false
	}
	for i := 0; i < 32; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

func isPlaceholderArtist(a string) bool {
	s := strings.TrimSpace(a)
	return s == "" || s == "WebDAV" || s == "WebDAV 音乐" || s == "未知歌手"
}

func strFromMap(m map[string]interface{}, keys ...string) string {
	for _, k := range keys {
		if v, ok := m[k]; ok && v != nil {
			s := strings.TrimSpace(fmt.Sprintf("%v", v))
			if s != "" && s != "<nil>" && s != "0" {
				return s
			}
		}
	}
	return ""
}

// enrichTrackAndLyrics auto-matches cover/album/artist & lyrics for WebDAV/local tracks and loads lyrics for all tracks.
func (s *AppServer) enrichTrackAndLyrics(t audio.Track, gen uint64) {
	defer func() {
		if r := recover(); r != nil {
			fmt.Fprintf(os.Stderr, "[PANIC] enrichTrackAndLyrics (%s): %v\n%s\n", t.Title, r, debug.Stack())
		}
	}()
	isCloudOrLocal := t.Source == "webdav" || t.WebDavPath != "" || t.Source == "local" || t.LocalPath != "" || t.Source == "cloud"
	matchedHash := ""
	matchedAlbumAudioID := ""
	matchKey := t.Hash
	if matchKey == "" {
		matchKey = t.ID
	}

	if isCloudOrLocal && (t.CoverURL == "" || t.AlbumName == "" || strings.HasPrefix(t.AlbumName, "/")) {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		kw := strings.TrimSpace(t.Title)
		if !isPlaceholderArtist(t.Artist) {
			kw = strings.TrimSpace(t.Artist + " " + t.Title)
		}
		if kw != "" {
			// 1. Try KuGou search to enrich cover, album, artist, and real song hash for lyrics
			if res, err := s.engine.Request(ctx, "GET", "/search", map[string]string{
				"keywords": kw, "type": "song", "page": "1", "pagesize": "5",
			}, nil); err == nil {
				if m, ok := res.(map[string]interface{}); ok {
					var lists []interface{}
					if arr, ok := m["lists"].([]interface{}); ok {
						lists = arr
					} else if arr, ok := m["info"].([]interface{}); ok {
						lists = arr
					}
					if len(lists) > 0 {
						if best, ok := lists[0].(map[string]interface{}); ok {
							cover := strFromMap(best, "Image", "sizable_cover", "union_cover", "img", "cover")
							cover = strings.ReplaceAll(cover, "{size}", "400")
							album := strFromMap(best, "AlbumName", "album_name")
							singer := strFromMap(best, "SingerName", "singername", "author_name")
							matchedHash = strFromMap(best, "FileHash", "HQFileHash", "SQFileHash", "hash")
							matchedAlbumAudioID = strFromMap(best, "MixSongID", "mixsongid", "album_audio_id", "AudioID")

							if cover != "" || album != "" || (isPlaceholderArtist(t.Artist) && singer != "") {
								s.player.UpdateCurrentTrackMeta(matchKey, func(cur *audio.Track) {
									if cover != "" && cur.CoverURL == "" {
										cur.CoverURL = cover
									}
									if album != "" && (cur.AlbumName == "" || strings.HasPrefix(cur.AlbumName, "/")) {
										cur.AlbumName = album
									}
									if singer != "" && isPlaceholderArtist(cur.Artist) {
										cur.Artist = singer
									}
								})
								if cover != "" {
									t.CoverURL = cover
								}
								if album != "" {
									t.AlbumName = album
								}
								if singer != "" && isPlaceholderArtist(t.Artist) {
									t.Artist = singer
								}
							}
						}
					}
				}
			}

			// 2. Fallback to NetEase search if KuGou returned no cover
			if t.CoverURL == "" {
				if songs, err := s.engine.SearchNetEaseSongs(ctx, kw, 3, 0); err == nil && len(songs) > 0 {
					best := songs[0]
					s.player.UpdateCurrentTrackMeta(matchKey, func(cur *audio.Track) {
						if best.CoverURL != "" && cur.CoverURL == "" {
							cur.CoverURL = best.CoverURL
						}
						if best.AlbumName != "" && (cur.AlbumName == "" || strings.HasPrefix(cur.AlbumName, "/")) {
							cur.AlbumName = best.AlbumName
						}
						if best.Artist != "" && isPlaceholderArtist(cur.Artist) {
							cur.Artist = best.Artist
						}
					})
				}
			}
		}
		cancel()
	}

	s.loadLyricsForTrack(t, matchedHash, matchedAlbumAudioID, gen)
}

func (s *AppServer) loadLyricsForTrack(t audio.Track, overrideHash, overrideAlbumAudioID string, gen uint64) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	var lines []services.LyricLine
	if t.LocalPath != "" {
		meta := tagger.ReadMetadata(t.LocalPath)
		if meta.Lyrics != "" {
			lines = services.ParseLyrics(meta.Lyrics)
		}
	}
	if len(lines) == 0 && (t.Source == "webdav" || t.WebDavPath != "") {
		s.mu.RLock()
		wc := s.webdavClient
		s.mu.RUnlock()
		if wc != nil {
			if lrc := wc.FetchCompanionLyric(ctx, t.WebDavPath); lrc != "" {
				lines = services.ParseLyrics(lrc)
			}
		}
	}
	if len(lines) == 0 && (t.Source == "netease" || strings.HasPrefix(t.Hash, "netease_")) {
		if l, _, err := s.engine.GetNetEaseLyric(ctx, t.Hash); err == nil {
			lines = l
		}
	}
	if len(lines) == 0 {
		searchHash := overrideHash
		if searchHash == "" && isHexHash32(t.Hash) {
			searchHash = t.Hash
		}
		searchAAID := overrideAlbumAudioID
		if searchAAID == "" {
			searchAAID = t.AlbumAudioID
		}
		kw := strings.TrimSpace(t.Title)
		if !isPlaceholderArtist(t.Artist) {
			kw = strings.TrimSpace(t.Artist + " - " + t.Title)
		}
		res, err := s.engine.Request(ctx, "GET", "/search/lyric", map[string]string{
			"hash": searchHash, "album_audio_id": searchAAID, "keyword": kw,
		}, nil)
		if err == nil {
			if m, ok := res.(map[string]interface{}); ok {
				if cands, ok := m["candidates"].([]interface{}); ok && len(cands) > 0 {
					if c0, ok := cands[0].(map[string]interface{}); ok {
						id := fmt.Sprintf("%v", c0["id"])
						ak := fmt.Sprintf("%v", c0["accesskey"])
						if lres, lerr := s.engine.Request(ctx, "GET", "/lyric", map[string]string{
							"id": id, "accesskey": ak, "fmt": "krc", "decode": "true",
						}, nil); lerr == nil {
							if lm, ok := lres.(map[string]interface{}); ok {
								if parsed, ok := lm["lines"].([]services.LyricLine); ok {
									lines = parsed
								}
							}
						}
					}
				}
			}
		}
	}
	// Final NetEase lyric fallback for WebDAV/local tracks if KuGou had no lyrics
	if len(lines) == 0 && (t.Source == "webdav" || t.WebDavPath != "" || t.Source == "local") {
		kw := strings.TrimSpace(t.Title)
		if !isPlaceholderArtist(t.Artist) {
			kw = strings.TrimSpace(t.Artist + " " + t.Title)
		}
		if songs, err := s.engine.SearchNetEaseSongs(ctx, kw, 1, 0); err == nil && len(songs) > 0 {
			if l, _, err := s.engine.GetNetEaseLyric(ctx, songs[0].Hash); err == nil && len(l) > 0 {
				lines = l
			}
		}
	}

	s.mu.Lock()
	if s.lyricGen != gen {
		s.mu.Unlock()
		return
	}
	s.currentLyrics = lines
	s.currentLyricsKey = trackLyricsKey(t)
	s.mu.Unlock()
	if s.lyricsWin != nil {
		if len(lines) > 0 {
			s.lyricsWin.SetLyrics(lines[0].Text, lines[0].Translation, 0)
		} else {
			s.lyricsWin.SetLyrics(t.Title+" - "+t.Artist, "纯音乐或暂无歌词", 0)
		}
	}
	s.broadcast("lyrics", map[string]interface{}{"hash": t.Hash, "lines": lines, "loading": false})
}

func (s *AppServer) loadClimaxForTrack(t audio.Track) {
	defer func() {
		if r := recover(); r != nil {
			fmt.Fprintf(os.Stderr, "[PANIC] loadClimaxForTrack (%s): %v\n%s\n", t.Title, r, debug.Stack())
		}
	}()
	if t.Hash == "" || t.Source == "local" || t.Source == "webdav" || t.Source == "netease" {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	res, err := s.engine.Request(ctx, "GET", "/song/climax", map[string]string{"hash": t.Hash}, nil)
	if err != nil {
		return
	}
	var arr []interface{}
	switch x := res.(type) {
	case []interface{}:
		arr = x
	case map[string]interface{}:
		arr, _ = x["data"].([]interface{})
	}
	if len(arr) > 0 {
		if item, ok := arr[0].(map[string]interface{}); ok {
			s.broadcast("climax", map[string]interface{}{"hash": t.Hash, "climax": item})
		}
	}
}

func (s *AppServer) fetchMetadataForDownload(ctx context.Context, item downloader.DownloadedItem) ([]byte, string) {
	var cover []byte
	if item.CoverURL != "" {
		if b, _, err := s.covers.FetchURL(ctx, item.CoverURL); err == nil {
			cover = b
		}
	}
	var lrc string
	if strings.HasPrefix(item.Hash, "netease_") {
		if lines, raw, err := s.engine.GetNetEaseLyric(ctx, item.Hash); err == nil {
			if len(lines) > 0 {
				lrc = tagger.FormatLyricsToLRC(lines)
			} else {
				lrc = raw
			}
		}
	} else {
		res, err := s.engine.Request(ctx, "GET", "/search/lyric", map[string]string{
			"hash": item.Hash, "album_audio_id": item.AlbumAudioID, "keyword": item.Artist + " - " + item.Title,
		}, nil)
		if err == nil {
			if m, ok := res.(map[string]interface{}); ok {
				if cands, ok := m["candidates"].([]interface{}); ok && len(cands) > 0 {
					if c0, ok := cands[0].(map[string]interface{}); ok {
						id := fmt.Sprintf("%v", c0["id"])
						ak := fmt.Sprintf("%v", c0["accesskey"])
						if lres, lerr := s.engine.Request(ctx, "GET", "/lyric", map[string]string{
							"id": id, "accesskey": ak, "fmt": "krc", "decode": "true",
						}, nil); lerr == nil {
							if lm, ok := lres.(map[string]interface{}); ok {
								if lines, ok := lm["lines"].([]services.LyricLine); ok && len(lines) > 0 {
									lrc = tagger.FormatLyricsToLRC(lines)
								}
							}
						}
					}
				}
			}
		}
	}
	return cover, lrc
}

func mapStatusOK(v interface{}) bool {
	m, ok := v.(map[string]interface{})
	if !ok {
		return false
	}
	switch x := m["status"].(type) {
	case float64:
		return int(x) == 1
	case int:
		return x == 1
	case int64:
		return x == 1
	case string:
		return strings.TrimSpace(x) == "1"
	}
	return false
}

func mapErrorCodeStr(v interface{}) string {
	m, ok := v.(map[string]interface{})
	if !ok {
		return ""
	}
	for _, k := range []string{"error_code", "errcode"} {
		if val, exists := m[k]; exists && val != nil {
			s := strings.TrimSpace(fmt.Sprintf("%v", val))
			if s != "" && s != "0" {
				return s
			}
		}
	}
	return ""
}

func extractMonthVipList(v interface{}) []map[string]interface{} {
	m, ok := v.(map[string]interface{})
	if !ok {
		return nil
	}
	var rawList interface{} = m["list"]
	if rawList == nil {
		if dm, ok := m["data"].(map[string]interface{}); ok {
			rawList = dm["list"]
		}
	}
	arr, ok := rawList.([]interface{})
	if !ok {
		return nil
	}
	out := make([]map[string]interface{}, 0, len(arr))
	for _, item := range arr {
		if im, ok := item.(map[string]interface{}); ok {
			out = append(out, im)
		}
	}
	return out
}

func (s *AppServer) performDailyVIPClaim(ctx context.Context) (storage.VipClaimState, interface{}, interface{}, interface{}) {
	sess := s.engine.SessionSnapshot()
	if !sess.IsLoggedIn() {
		st := storage.VipClaimState{
			LastStatus:  "failed",
			LastMessage: "请先登录酷狗账号",
			LastTime:    time.Now().UnixMilli(),
		}
		return st, nil, nil, nil
	}
	today := time.Now().Format("2006-01-02")
	runKey := sess.UserID + "@" + today

	recordRes, recErr := s.engine.Request(ctx, "GET", "/youth/month/vip/record", nil, nil)
	var dayRes, upRes interface{}
	status := "failed"
	msg := "签到领取失败，请稍后重试"

	var todayItem map[string]interface{}
	if recErr == nil {
		for _, it := range extractMonthVipList(recordRes) {
			if strings.TrimSpace(fmt.Sprintf("%v", it["day"])) == today {
				todayItem = it
				break
			}
		}
	}

	if todayItem == nil {
		var err error
		dayRes, err = s.engine.Request(ctx, "GET", "/youth/day/vip", nil, nil)
		if err != nil {
			status = "failed"
			msg = "领取失败：" + err.Error()
		} else if !mapStatusOK(dayRes) {
			ec := mapErrorCodeStr(dayRes)
			status = "failed"
			if ec != "" {
				msg = fmt.Sprintf("领取失败（错误码 %s）", ec)
			} else {
				msg = "领取失败，请确认账号状态后重试"
			}
		} else {
			select {
			case <-ctx.Done():
			case <-time.After(time.Second):
			}
			upRes, _ = s.engine.Request(ctx, "GET", "/youth/day/vip/upgrade", nil, nil)
			status = "success"
			if mapStatusOK(upRes) {
				msg = "今日已签到并升级为概念版 VIP"
			} else {
				msg = "今日 VIP 已领取，升级暂未成功"
			}
			if fresh, ferr := s.engine.Request(ctx, "GET", "/youth/month/vip/record", nil, nil); ferr == nil {
				recordRes = fresh
			}
		}
	} else {
		vipType := strings.ToLower(strings.TrimSpace(fmt.Sprintf("%v", todayItem["vip_type"])))
		if vipType == "tvip" {
			upRes, _ = s.engine.Request(ctx, "GET", "/youth/day/vip/upgrade", nil, nil)
			if mapStatusOK(upRes) {
				status = "success"
				msg = "已升级为概念版 VIP"
				if fresh, ferr := s.engine.Request(ctx, "GET", "/youth/month/vip/record", nil, nil); ferr == nil {
					recordRes = fresh
				}
			} else {
				status = "alreadyClaimed"
				msg = "今日畅听 VIP 已领取"
			}
		} else {
			status = "alreadyClaimed"
			msg = "今日已签到，概念版 VIP 已领取"
		}
	}

	prev := s.store.VipClaim()
	st := storage.VipClaimState{
		LastRunKey:  prev.LastRunKey,
		LastStatus:  status,
		LastMessage: msg,
		LastTime:    time.Now().UnixMilli(),
	}
	if status == "success" || status == "alreadyClaimed" {
		st.LastRunKey = runKey
	}
	s.store.SetVipClaim(st)
	return st, dayRes, upRes, recordRes
}

func (s *AppServer) maybeAutoClaimVIP() {
	if !s.store.Settings().AutoClaimVIP {
		return
	}
	sess := s.engine.SessionSnapshot()
	if !sess.IsLoggedIn() {
		return
	}
	runKey := sess.UserID + "@" + time.Now().Format("2006-01-02")
	if s.store.VipClaim().LastRunKey == runKey {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_, _, _, _ = s.performDailyVIPClaim(ctx)
}

func (s *AppServer) isAuthorizedLocalPath(target string) bool {
	absTarget, err := filepath.Abs(filepath.Clean(target))
	if err != nil {
		return false
	}
	if eval, err := filepath.EvalSymlinks(absTarget); err == nil {
		absTarget = eval
	}
	st := s.store.Settings()
	allowedRoots := make([]string, 0, len(st.LocalMusicDirs)+2)
	allowedRoots = append(allowedRoots, st.LocalMusicDirs...)
	if st.DownloadDir != "" {
		allowedRoots = append(allowedRoots, st.DownloadDir)
	}
	if s.dlMgr != nil && s.dlMgr.DownloadDir() != "" {
		allowedRoots = append(allowedRoots, s.dlMgr.DownloadDir())
	}
	lowerTarget := strings.ToLower(absTarget)
	for _, root := range allowedRoots {
		root = strings.TrimSpace(root)
		if root == "" {
			continue
		}
		absRoot, err := filepath.Abs(filepath.Clean(root))
		if err != nil {
			continue
		}
		if eval, err := filepath.EvalSymlinks(absRoot); err == nil {
			absRoot = eval
		}
		rel, err := filepath.Rel(strings.ToLower(absRoot), lowerTarget)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return true
		}
	}
	return false
}

func (s *AppServer) corsAndAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if s.listener != nil {
			expectedHost := s.listener.Addr().String()
			if !strings.EqualFold(r.Host, expectedHost) {
				http.Error(w, "forbidden host", http.StatusForbidden)
				return
			}
			if origin := r.Header.Get("Origin"); origin != "" && !strings.EqualFold(origin, "http://"+expectedHost) {
				http.Error(w, "forbidden origin", http.StatusForbidden)
				return
			}
		}
		if strings.HasPrefix(r.URL.Path, "/api/") {
			tok := r.Header.Get("X-App-Token")
			if tok == "" && r.Method == http.MethodGet && (r.URL.Path == "/api/events" || r.URL.Path == "/api/cover" || r.URL.Path == "/api/proxy/media") {
				tok = r.URL.Query().Get("token")
			}
			if subtle.ConstantTimeCompare([]byte(tok), []byte(s.token)) != 1 {
				writeJSON(w, http.StatusUnauthorized, map[string]interface{}{"error": "unauthorized"})
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, code int, v interface{}) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func readJSONBody(r *http.Request, dst interface{}) error {
	defer r.Body.Close()
	return json.NewDecoder(io.LimitReader(r.Body, 4*1024*1024)).Decode(dst)
}

func (s *AppServer) registerRoutes(mux *http.ServeMux) {
	// ---- SSE real-time stream ----
	mux.HandleFunc("/api/events", func(w http.ResponseWriter, r *http.Request) {
		flusher, ok := w.(http.Flusher)
		if !ok {
			http.Error(w, "streaming unsupported", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		w.Header().Set("Cache-Control", "no-cache")
		w.Header().Set("Connection", "keep-alive")
		cl := &sseClient{ch: make(chan []byte, 64)}
		s.mu.Lock()
		s.sseClients[cl] = struct{}{}
		s.mu.Unlock()
		defer func() {
			s.mu.Lock()
			delete(s.sseClients, cl)
			s.mu.Unlock()
		}()
		// Push initial snapshot
		initData, _ := json.Marshal(map[string]interface{}{"event": "player_state", "data": s.player.State()})
		_, _ = w.Write([]byte("data: " + string(initData) + "\n\n"))
		flusher.Flush()
		for {
			select {
			case <-r.Context().Done():
				return
			case msg := <-cl.ch:
				_, _ = w.Write(msg)
				flusher.Flush()
			}
		}
	})

	// ---- KuGou Engine Generic Proxy ----
	mux.HandleFunc("/api/kg/", func(w http.ResponseWriter, r *http.Request) {
		kgPath := "/" + strings.TrimPrefix(r.URL.Path, "/api/kg/")
		params := make(map[string]string)
		for k, vals := range r.URL.Query() {
			if k != "token" && len(vals) > 0 {
				params[k] = vals[0]
			}
		}
		var body map[string]interface{}
		if r.Method == "POST" {
			_ = readJSONBody(r, &body)
		}
		res, err := s.engine.Request(r.Context(), r.Method, kgPath, params, body)
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]interface{}{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, res)
	})

	// ---- NetEase Dual Source ----
	mux.HandleFunc("/api/netease/search", func(w http.ResponseWriter, r *http.Request) {
		kw := r.URL.Query().Get("keywords")
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		offset, _ := strconv.Atoi(r.URL.Query().Get("offset"))
		songs, err := s.engine.SearchNetEaseSongs(r.Context(), kw, limit, offset)
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]interface{}{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]interface{}{"songs": songs})
	})
	mux.HandleFunc("/api/netease/search/mv", func(w http.ResponseWriter, r *http.Request) {
		kw := r.URL.Query().Get("keywords")
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		offset, _ := strconv.Atoi(r.URL.Query().Get("offset"))
		mvs, err := s.engine.SearchNetEaseMVs(r.Context(), kw, limit, offset)
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]interface{}{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]interface{}{"mvs": mvs})
	})
	mux.HandleFunc("/api/netease/mv/url", func(w http.ResponseWriter, r *http.Request) {
		id := r.URL.Query().Get("id")
		resVal, _ := strconv.Atoi(r.URL.Query().Get("r"))
		var resolutions []int
		if r.URL.Query().Get("withResolutions") == "1" {
			if list, err := s.engine.GetNetEaseMVResolutions(r.Context(), id); err == nil {
				resolutions = list
			}
			if resVal == 0 && len(resolutions) > 0 {
				resVal = resolutions[0]
			}
		}
		mvURL, actualR, err := s.engine.GetNetEaseMVURL(r.Context(), id, resVal)
		if err != nil && resVal > 0 {
			mvURL, actualR, err = s.engine.GetNetEaseMVURL(r.Context(), id, 0)
		}
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]interface{}{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]interface{}{
			"url":         mvURL,
			"r":           actualR,
			"resolutions": resolutions,
		})
	})

	// ---- Auth & Multi-Account & VIP ----
	mux.HandleFunc("/api/auth/session", func(w http.ResponseWriter, r *http.Request) {
		sess := s.engine.SessionSnapshot()
		writeJSON(w, http.StatusOK, map[string]interface{}{
			"loggedIn": sess.IsLoggedIn(),
			"session":  sess,
			"accounts": s.store.Accounts(),
			"vipClaim": s.store.VipClaim(),
		})
	})
	mux.HandleFunc("/api/auth/accounts/save", func(w http.ResponseWriter, r *http.Request) {
		var acc services.AccountProfile
		if err := readJSONBody(r, &acc); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		if acc.Session.UserID == "" {
			acc.Session = s.engine.SessionSnapshot()
			acc.UserID = acc.Session.UserID
		}
		writeJSON(w, 200, map[string]interface{}{"accounts": s.store.UpsertAccount(acc)})
	})
	mux.HandleFunc("/api/auth/accounts/switch", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ UserID string `json:"userid"` }
		_ = readJSONBody(r, &req)
		for _, a := range s.store.Accounts() {
			if a.UserID == req.UserID {
				s.engine.SetSession(a.Session)
				writeJSON(w, 200, map[string]interface{}{"ok": true, "session": s.engine.SessionSnapshot()})
				return
			}
		}
		writeJSON(w, 404, map[string]string{"error": "account not found"})
	})
	mux.HandleFunc("/api/auth/accounts/remove", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ UserID string `json:"userid"` }
		_ = readJSONBody(r, &req)
		writeJSON(w, 200, map[string]interface{}{"accounts": s.store.RemoveAccount(req.UserID)})
	})
	mux.HandleFunc("/api/vip/claim", func(w http.ResponseWriter, r *http.Request) {
		st, res1, res2, rec := s.performDailyVIPClaim(r.Context())
		writeJSON(w, 200, map[string]interface{}{
			"status":  st.LastStatus,
			"message": st.LastMessage,
			"dayVip":  res1,
			"upgrade": res2,
			"record":  rec,
			"state":   st,
		})
	})

	// ---- Player Control & DSP Effects ----
	mux.HandleFunc("/api/player/state", func(w http.ResponseWriter, r *http.Request) {
		s.mu.RLock()
		lrc := s.currentLyrics
		s.mu.RUnlock()
		writeJSON(w, 200, map[string]interface{}{
			"state":         s.player.State(),
			"lyrics":        lrc,
			"eqPresets":     audio.EQPresets,
			"effectProfiles": audio.EffectProfiles,
			"eqBandsHz":     audio.EQBandCentersHz,
		})
	})
	mux.HandleFunc("/api/player/play", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Track *audio.Track  `json:"track"`
			Queue []audio.Track `json:"queue"`
			Index int           `json:"index"`
		}
		if err := readJSONBody(r, &req); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		var err error
		if len(req.Queue) > 0 {
			err = s.player.SetQueueAndPlay(req.Queue, req.Index)
		} else if req.Track != nil {
			err = s.player.PlayTrack(*req.Track)
		}
		if err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/toggle", func(w http.ResponseWriter, r *http.Request) {
		s.player.TogglePlayPause()
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/pause", func(w http.ResponseWriter, r *http.Request) {
		s.player.Pause()
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/next", func(w http.ResponseWriter, r *http.Request) {
		_ = s.player.Next()
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/prev", func(w http.ResponseWriter, r *http.Request) {
		_ = s.player.Prev()
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/seek", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ PositionMs int64 `json:"positionMs"` }
		_ = readJSONBody(r, &req)
		s.player.SeekMs(req.PositionMs)
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/mode", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Mode audio.PlayMode `json:"mode"` }
		_ = readJSONBody(r, &req)
		s.player.SetMode(req.Mode)
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/quality", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Quality string `json:"quality"` }
		_ = readJSONBody(r, &req)
		s.player.SetQuality(req.Quality)
		s.store.UpdateSettings(func(cfg *storage.AppSettings) { cfg.AudioQuality = req.Quality })
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/effects", func(w http.ResponseWriter, r *http.Request) {
		var cfg audio.EffectsConfig
		if err := readJSONBody(r, &cfg); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		s.player.UpdateEffects(cfg)
		s.store.UpdateSettings(func(st *storage.AppSettings) { st.Effects = cfg })
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/sleep", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Minutes int `json:"minutes"` }
		_ = readJSONBody(r, &req)
		s.player.SetSleepTimer(req.Minutes)
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/queue/next", func(w http.ResponseWriter, r *http.Request) {
		var t audio.Track
		if err := readJSONBody(r, &t); err == nil {
			s.player.EnqueueNext(t)
		}
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/queue/append", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Tracks []audio.Track `json:"tracks"`
		}
		if err := readJSONBody(r, &req); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		s.player.AppendToQueue(req.Tracks)
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/queue/remove", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Index int `json:"index"` }
		_ = readJSONBody(r, &req)
		s.player.RemoveFromQueue(req.Index)
		writeJSON(w, 200, s.player.State())
	})
	mux.HandleFunc("/api/player/queue/clear", func(w http.ResponseWriter, r *http.Request) {
		s.player.ClearQueue()
		writeJSON(w, 200, s.player.State())
	})

	// ---- Cover & Media Stream Proxy (MV / WebDAV / KuGou UA injection) ----
	mux.HandleFunc("/api/cover", func(w http.ResponseWriter, r *http.Request) {
		localPath := r.URL.Query().Get("local")
		rawURL := r.URL.Query().Get("url")
		if localPath != "" {
			if !s.isAuthorizedLocalPath(localPath) {
				http.Error(w, "forbidden local path", http.StatusForbidden)
				return
			}
			if data, mime, ok := s.covers.GetFromLocalPath(localPath); ok {
				w.Header().Set("Content-Type", mime)
				w.Header().Set("Cache-Control", "public, max-age=86400")
				_, _ = w.Write(data)
				return
			}
		}
		if rawURL != "" {
			if data, mime, err := s.covers.FetchURL(r.Context(), rawURL); err == nil {
				w.Header().Set("Content-Type", mime)
				w.Header().Set("Cache-Control", "public, max-age=86400")
				_, _ = w.Write(data)
				return
			}
		}
		http.NotFound(w, r)
	})
	mux.HandleFunc("/api/proxy/media", func(w http.ResponseWriter, r *http.Request) {
		target := r.URL.Query().Get("url")
		if target == "" {
			http.Error(w, "missing url", 400)
			return
		}
		u, err := url.Parse(target)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			http.Error(w, "invalid url", 400)
			return
		}
		preq, err := http.NewRequestWithContext(r.Context(), "GET", target, nil)
		if err != nil {
			http.Error(w, "invalid request", 400)
			return
		}
		if rng := r.Header.Get("Range"); rng != "" {
			preq.Header.Set("Range", rng)
		}
		if strings.Contains(strings.ToLower(target), "kugou") {
			preq.Header.Set("User-Agent", config.KugouUserAgent)
		} else {
			preq.Header.Set("User-Agent", config.NetEaseUA)
			preq.Header.Set("Referer", config.NetEaseReferer)
		}
		resp, err := s.safeStreamClient.Do(preq)
		if err != nil {
			http.Error(w, err.Error(), 502)
			return
		}
		defer resp.Body.Close()
		for _, hk := range []string{"Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"} {
			if v := resp.Header.Get(hk); v != "" {
				w.Header().Set(hk, v)
			}
		}
		w.WriteHeader(resp.StatusCode)
		_, _ = io.Copy(w, resp.Body)
	})

	// ---- Local Music ----
	mux.HandleFunc("/api/local/list", func(w http.ResponseWriter, r *http.Request) {
		s.mu.RLock()
		songs := append([]localmedia.LocalSong(nil), s.localSongs...)
		s.mu.RUnlock()
		writeJSON(w, 200, map[string]interface{}{
			"dirs":  s.store.Settings().LocalMusicDirs,
			"songs": songs,
		})
	})
	mux.HandleFunc("/api/local/scan", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Dirs []string `json:"dirs"` }
		_ = readJSONBody(r, &req)
		dirs := req.Dirs
		if len(dirs) > 0 {
			s.store.UpdateSettings(func(st *storage.AppSettings) { st.LocalMusicDirs = dirs })
		} else {
			dirs = s.store.Settings().LocalMusicDirs
		}
		s.mu.Lock()
		if s.scanCancel != nil {
			s.scanCancel()
		}
		s.scanGen++
		gen := s.scanGen
		ctx, cancel := context.WithCancel(context.Background())
		s.scanCancel = cancel
		s.mu.Unlock()
		go func() {
			songs, err := localmedia.ScanDirs(ctx, dirs, func(done, total int) {
				s.broadcast("local_scan", map[string]interface{}{"done": done, "total": total})
			})
			if err == nil && ctx.Err() == nil {
				s.mu.Lock()
				if s.scanGen != gen {
					s.mu.Unlock()
					return
				}
				s.localSongs = songs
				s.mu.Unlock()
				s.broadcast("local_scan", map[string]interface{}{"done": len(songs), "total": len(songs), "completed": true, "songs": songs})
			}
		}()
		writeJSON(w, 200, map[string]bool{"started": true})
	})
	mux.HandleFunc("/api/local/pick-dir", func(w http.ResponseWriter, r *http.Request) {
		dir := win32.BrowseFolderDialog("选择音乐文件夹")
		writeJSON(w, 200, map[string]string{"dir": dir})
	})

	// ---- Downloads ----
	mux.HandleFunc("/api/downloads/list", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]interface{}{
			"downloadDir": s.dlMgr.DownloadDir(),
			"items":       s.dlMgr.Items(),
			"tasks":       s.dlMgr.ActiveTasks(),
		})
	})
	mux.HandleFunc("/api/downloads/start", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Track   audio.Track `json:"track"`
			Quality string      `json:"quality"`
		}
		if err := readJSONBody(r, &req); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		reqQ := strings.TrimSpace(req.Quality)
		if reqQ == "" {
			reqQ = s.store.Settings().DownloadQuality
		}
		if reqQ == "" {
			reqQ = "high"
		}
		urlStr, hdrs, actualQ, err := s.resolveDownloadTrack(r.Context(), req.Track, reqQ)
		if err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		if !strings.HasPrefix(urlStr, "http://") && !strings.HasPrefix(urlStr, "https://") {
			writeJSON(w, 400, map[string]string{"error": "该歌曲已是本地或已下载文件，无需重复下载"})
			return
		}
		task := s.dlMgr.EnqueueDownload(downloader.DownloadedItem{
			Hash: req.Track.Hash, Title: req.Track.Title, Artist: req.Track.Artist,
			AlbumName: req.Track.AlbumName, AlbumID: req.Track.AlbumID, AlbumAudioID: req.Track.AlbumAudioID,
			CoverURL: req.Track.CoverURL, Quality: actualQ, DurationMs: req.Track.DurationMs,
		}, reqQ, urlStr, hdrs)
		writeJSON(w, 200, task)
	})
	mux.HandleFunc("/api/downloads/cancel", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ ID string `json:"id"` }
		_ = readJSONBody(r, &req)
		s.dlMgr.CancelTask(req.ID)
		writeJSON(w, 200, map[string]interface{}{"tasks": s.dlMgr.ActiveTasks()})
	})
	mux.HandleFunc("/api/downloads/reveal", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ID   string `json:"id"`
			Path string `json:"path"`
		}
		if err := readJSONBody(r, &req); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		target := strings.TrimSpace(req.Path)
		if target == "" && req.ID != "" {
			if it, ok := s.dlMgr.FindItem(req.ID); ok {
				target = it.FilePath
			}
		}
		if target == "" || !s.isAuthorizedLocalPath(target) {
			writeJSON(w, 403, map[string]string{"error": "无效的文件路径"})
			return
		}
		if err := win32.RevealFileInExplorer(target); err != nil {
			writeJSON(w, 404, map[string]string{"error": "文件不存在或无法打开所在位置"})
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	})
	mux.HandleFunc("/api/downloads/delete", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ ID string `json:"id"` }
		_ = readJSONBody(r, &req)
		_ = s.dlMgr.DeleteDownloaded(req.ID)
		writeJSON(w, 200, map[string]interface{}{"items": s.dlMgr.Items()})
	})
	mux.HandleFunc("/api/downloads/open-dir", func(w http.ResponseWriter, r *http.Request) {
		win32.OpenExternalURL(s.dlMgr.DownloadDir())
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	// ---- WebDAV ----
	mux.HandleFunc("/api/webdav/config", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			cfg := s.store.Settings().WebDAV
			cfg.Password = "" // never echo raw password unnecessarily; client can leave blank to keep existing
			writeJSON(w, 200, map[string]interface{}{
				"config":      cfg,
				"hasPassword": s.store.Settings().WebDAV.Password != "",
			})
			return
		}
		var cfg webdav.Config
		if err := readJSONBody(r, &cfg); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		if cfg.Password == "" {
			cfg.Password = s.store.Settings().WebDAV.Password
		}
		cl := webdav.NewClient(cfg)
		if err := cl.TestConnection(r.Context()); err != nil {
			writeJSON(w, 400, map[string]string{"error": "连接失败: " + err.Error()})
			return
		}
		cfg.LastSyncTime = time.Now().Format(time.RFC3339)
		s.mu.Lock()
		s.webdavClient = cl
		s.mu.Unlock()
		s.store.UpdateSettings(func(st *storage.AppSettings) { st.WebDAV = cfg })
		writeJSON(w, 200, map[string]interface{}{"ok": true})
	})
	mux.HandleFunc("/api/webdav/list", func(w http.ResponseWriter, r *http.Request) {
		s.mu.RLock()
		wc := s.webdavClient
		s.mu.RUnlock()
		if wc == nil {
			writeJSON(w, 400, map[string]string{"error": "请先配置 WebDAV 服务器"})
			return
		}
		dir := r.URL.Query().Get("path")
		items, err := wc.ListDir(r.Context(), dir)
		if err != nil {
			writeJSON(w, 502, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, 200, map[string]interface{}{"path": dir, "items": items})
	})

	// ---- Audio Identify (System Loopback / Mic) ----
	mux.HandleFunc("/api/identify/start", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Source string `json:"source"` }
		_ = readJSONBody(r, &req)
		if err := s.capturer.Start(req.Source); err != nil {
			writeJSON(w, 500, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, 200, map[string]bool{"capturing": true})
	})
	mux.HandleFunc("/api/identify/match", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ DurationMs int `json:"durationMs"` }
		_ = readJSONBody(r, &req)
		pcm, err := s.capturer.SnapshotPCM8k(req.DurationMs)
		if err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		cands, err := s.engine.IdentifyMusic(r.Context(), pcm)
		if err != nil {
			writeJSON(w, 502, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, 200, map[string]interface{}{"candidates": cands})
	})
	mux.HandleFunc("/api/identify/stop", func(w http.ResponseWriter, r *http.Request) {
		s.capturer.Stop()
		writeJSON(w, 200, map[string]bool{"capturing": false})
	})

	// ---- History, Stats, Favorites, Search History ----
	mux.HandleFunc("/api/history", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			s.store.ClearPlayHistory()
		}
		writeJSON(w, 200, map[string]interface{}{
			"history": s.store.PlayHistory(),
			"stats":   s.store.StatsView(),
		})
	})
	mux.HandleFunc("/api/favorites", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "POST" {
			var t audio.Track
			if err := readJSONBody(r, &t); err == nil {
				liked, favs := s.store.ToggleFavorite(t)
				writeJSON(w, 200, map[string]interface{}{"liked": liked, "favorites": favs})
				return
			}
		}
		writeJSON(w, 200, map[string]interface{}{"favorites": s.store.Favorites()})
	})
	mux.HandleFunc("/api/search/history", func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case "POST":
			var req struct{ Keyword string `json:"keyword"` }
			_ = readJSONBody(r, &req)
			writeJSON(w, 200, map[string]interface{}{"items": s.store.AddSearchHistory(req.Keyword)})
		case "DELETE":
			s.store.ClearSearchHistory()
			writeJSON(w, 200, map[string]interface{}{"items": []string{}})
		default:
			writeJSON(w, 200, map[string]interface{}{"items": s.store.SearchHistory()})
		}
	})

	// ---- Settings, Cache, Window Control & Update ----
	mux.HandleFunc("/api/settings", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			st := s.store.Settings()
			st.WebDAV.Password = ""
			winMode := "webview"
			maximized := false
			if s.mainWin != nil {
				if s.mainWin.IsBrowserOnly() {
					winMode = "browser"
				}
				maximized = s.mainWin.IsMaximized()
			}
			writeJSON(w, 200, map[string]interface{}{
				"settings": st,
				"app": map[string]interface{}{
					"name":       config.AppName,
					"version":    config.AppVersion,
					"arch":       config.ArchLabel(),
					"windowMode": winMode,
					"maximized":  maximized,
				},
			})
			return
		}
		var patch storage.AppSettings
		if err := readJSONBody(r, &patch); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		prev := s.store.Settings()
		if patch.WebDAV.Password == "" {
			patch.WebDAV.Password = prev.WebDAV.Password
		}
		if patch.DownloadDir != "" && patch.DownloadDir != prev.DownloadDir {
			if err := s.dlMgr.SetDownloadDir(patch.DownloadDir); err != nil {
				writeJSON(w, 400, map[string]string{"error": err.Error()})
				return
			}
		}
		if patch.LaunchAtStartup != prev.LaunchAtStartup {
			_ = win32.SetLaunchAtStartup(patch.LaunchAtStartup)
		}
		updated := s.store.UpdateSettings(func(cur *storage.AppSettings) {
			*cur = patch
		})
		if updated.WebDAV != prev.WebDAV {
			s.mu.Lock()
			if updated.WebDAV.ServerURL != "" {
				s.webdavClient = webdav.NewClient(updated.WebDAV)
			} else {
				s.webdavClient = nil
			}
			s.mu.Unlock()
		}
		s.player.SetQuality(updated.AudioQuality)
		s.player.UpdateEffects(updated.Effects)
		s.applyLyricsStyle(updated.DesktopLyrics)
		safe := sanitizeSettings(updated)
		s.broadcast("settings", safe)
		writeJSON(w, 200, map[string]interface{}{"settings": safe})
	})

	mux.HandleFunc("/api/cache/info", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			_ = s.covers.ClearDisk()
			clearDirFiles(s.paths.PlayCacheDir)
		}
		writeJSON(w, 200, map[string]interface{}{
			"imageCacheBytes": dirSize(s.paths.ImageDir),
			"playCacheBytes":  dirSize(s.paths.PlayCacheDir),
		})
	})
	mux.HandleFunc("/api/update/check", func(w http.ResponseWriter, r *http.Request) {
		info, err := updater.CheckForUpdate(r.Context())
		if err != nil {
			writeJSON(w, 200, map[string]interface{}{"info": info, "error": err.Error()})
			return
		}
		writeJSON(w, 200, map[string]interface{}{"info": info})
	})
	mux.HandleFunc("/api/open-url", func(w http.ResponseWriter, r *http.Request) {
		var req struct{ URL string `json:"url"` }
		if err := readJSONBody(r, &req); err != nil {
			writeJSON(w, 400, map[string]string{"error": err.Error()})
			return
		}
		u, err := url.Parse(strings.TrimSpace(req.URL))
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			writeJSON(w, 400, map[string]string{"error": "仅允许打开 http/https 链接"})
			return
		}
		win32.OpenExternalURL(u.String())
		writeJSON(w, 200, map[string]bool{"ok": true})
	})
	mux.HandleFunc("/api/window/action", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Action string `json:"action"`
			Edge   string `json:"edge"`
		}
		_ = readJSONBody(r, &req)
		if s.mainWin != nil {
			switch req.Action {
			case "minimize":
				s.mainWin.Minimize()
			case "maximize":
				s.mainWin.ToggleMaximize()
			case "drag":
				s.mainWin.StartDrag()
			case "resize":
				s.mainWin.StartResize(req.Edge)
			case "fullscreen_enter":
				s.mainWin.SetFullscreen(true)
			case "fullscreen_exit":
				s.mainWin.SetFullscreen(false)
			case "close":
				s.mainWin.RequestClose()
			}
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	// ---- Embedded Static Frontend ----
	sub, err := fs.Sub(embeddedFrontend, "dist")
	if err == nil {
		fileServer := http.FileServer(http.FS(sub))
		mux.Handle("/", fileServer)
	}
}

func dirSize(dir string) int64 {
	var total int64
	_ = filepath.Walk(dir, func(_ string, info os.FileInfo, err error) error {
		if err == nil && !info.IsDir() {
			total += info.Size()
		}
		return nil
	})
	return total
}

func clearDirFiles(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if !e.IsDir() {
			_ = os.Remove(filepath.Join(dir, e.Name()))
		}
	}
}
