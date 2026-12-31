package storage

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"ecellsmusic/internal/audio"
	"ecellsmusic/internal/services"
	"ecellsmusic/internal/webdav"
)

type DesktopLyricsSettings struct {
	Enabled       bool    `json:"enabled"`
	Locked        bool    `json:"locked"`
	DualLine      bool    `json:"dualLine"`
	FontSize      int     `json:"fontSize"`
	FontFamily    string  `json:"fontFamily"`
	ActiveColor   string  `json:"activeColor"`
	InactiveColor string  `json:"inactiveColor"`
	OutlineColor  string  `json:"outlineColor"`
	Opacity       float64 `json:"opacity"`
	PosX          int     `json:"posX"`
	PosY          int     `json:"posY"`
	Width         int     `json:"width"`
	Height        int     `json:"height"`
}

type AppSettings struct {
	ThemeMode       string                `json:"themeMode"`   // light | dark | system
	Skin            string                `json:"skin"`        // netease | kugou | ecells
	FontScale       float64               `json:"fontScale"`   // 1.0 | 1.1 | 1.2
	AudioQuality    string                `json:"audioQuality"`
	DownloadQuality string                `json:"downloadQuality"`
	DownloadDir     string                `json:"downloadDir"`
	LocalMusicDirs  []string              `json:"localMusicDirs"`
	AutoClaimVIP    bool                  `json:"autoClaimVip"`
	CloseToTray     bool                  `json:"closeToTray"`
	LaunchAtStartup bool                  `json:"launchAtStartup"`
	GlobalHotkeys   bool                  `json:"globalHotkeys"`
	LyricOffsetMs   int64                 `json:"lyricOffsetMs"`
	Effects         audio.EffectsConfig   `json:"effects"`
	DesktopLyrics   DesktopLyricsSettings `json:"desktopLyrics"`
	WebDAV          webdav.Config         `json:"webdav"`
}

func DefaultSettings(defaultDLDir string) AppSettings {
	return AppSettings{
		ThemeMode:     "light",
		Skin:          "netease",
		FontScale:       1.0,
		AudioQuality:    "320",
		DownloadQuality: "high",
		DownloadDir:     defaultDLDir,
		AutoClaimVIP:  true,
		CloseToTray:   true,
		GlobalHotkeys: true,
		Effects:       audio.DefaultEffectsConfig(),
		DesktopLyrics: DesktopLyricsSettings{
			Enabled:       false,
			Locked:        false,
			DualLine:      true,
			FontSize:      28,
			FontFamily:    "Microsoft YaHei UI",
			ActiveColor:   "#EC4141",
			InactiveColor: "#FFFFFF",
			OutlineColor:  "#222222",
			Opacity:       0.95,
			PosX:          -1,
			PosY:          -1,
			Width:         820,
			Height:        116,
		},
		WebDAV: webdav.Config{RootPath: "/"},
	}
}

type HistoryEntry struct {
	Track    audio.Track `json:"track"`
	PlayedAt int64       `json:"playedAt"`
}

type RankItem struct {
	Name  string `json:"name"`
	Count int    `json:"count"`
}

type PlaybackStats struct {
	TotalPlays      int            `json:"totalPlays"`
	TotalListenMs   int64          `json:"totalListenMs"`
	ArtistPlayCount map[string]int `json:"artistPlayCount"`
	SongPlayCount   map[string]int `json:"songPlayCount"`
	FirstPlayUnix   int64          `json:"firstPlayUnix"`
}

type PlaybackStatsView struct {
	TotalPlays    int        `json:"totalPlays"`
	TotalListenMs int64      `json:"totalListenMs"`
	FirstPlayUnix int64      `json:"firstPlayUnix"`
	TopArtists    []RankItem `json:"topArtists"`
	TopSongs      []RankItem `json:"topSongs"`
}

type VipClaimState struct {
	LastRunKey  string `json:"lastRunKey"`
	LastStatus  string `json:"lastStatus"`
	LastMessage string `json:"lastMessage"`
	LastTime    int64  `json:"lastTime"`
}

type StoreData struct {
	Settings      AppSettings               `json:"settings"`
	Accounts      []services.AccountProfile `json:"accounts"`
	SearchHistory []string                  `json:"searchHistory"`
	PlayHistory   []HistoryEntry            `json:"playHistory"`
	Stats         PlaybackStats             `json:"stats"`
	Favorites     []audio.Track             `json:"favorites"`
	VipClaim      VipClaimState             `json:"vipClaim"`
	SavedQueue    []audio.Track             `json:"savedQueue"`
	SavedIndex    int                       `json:"savedIndex"`
	SavedPosMs    int64                     `json:"savedPosMs"`
	SavedMode     audio.PlayMode            `json:"savedMode,omitempty"`
}

type Store struct {
	mu   sync.RWMutex
	path string
	data StoreData
}

func NewStore(dataDir, defaultDLDir string) *Store {
	s := &Store{
		path: filepath.Join(dataDir, "app_state.json"),
		data: StoreData{
			Settings: DefaultSettings(defaultDLDir),
			Stats: PlaybackStats{
				ArtistPlayCount: make(map[string]int),
				SongPlayCount:   make(map[string]int),
			},
			SavedIndex: -1,
		},
	}
	if raw, err := os.ReadFile(s.path); err == nil {
		_ = json.Unmarshal(raw, &s.data)
		s.data.Settings.WebDAV.Password = unprotectSecret(s.data.Settings.WebDAV.Password)
		for i := range s.data.Accounts {
			s.data.Accounts[i].Session.Token = unprotectSecret(s.data.Accounts[i].Session.Token)
			s.data.Accounts[i].Session.VipToken = unprotectSecret(s.data.Accounts[i].Session.VipToken)
			s.data.Accounts[i].Session.T1 = unprotectSecret(s.data.Accounts[i].Session.T1)
		}
		if s.data.Stats.ArtistPlayCount == nil {
			s.data.Stats.ArtistPlayCount = make(map[string]int)
		}
		if s.data.Stats.SongPlayCount == nil {
			s.data.Stats.SongPlayCount = make(map[string]int)
		}
		if s.data.Settings.DownloadDir == "" {
			s.data.Settings.DownloadDir = defaultDLDir
		}
		if s.data.Settings.DownloadQuality == "" {
			s.data.Settings.DownloadQuality = "high"
		}
		if s.data.Settings.Skin == "" {
			s.data.Settings.Skin = "netease"
		}
		if s.data.Settings.FontScale <= 0 {
			s.data.Settings.FontScale = 1.0
		}
		if s.data.Settings.DesktopLyrics.FontSize <= 0 {
			s.data.Settings.DesktopLyrics = DefaultSettings(defaultDLDir).DesktopLyrics
		}
	}
	return s
}

func (s *Store) saveLocked() {
	diskData := s.data
	diskData.Settings.WebDAV.Password = protectSecret(diskData.Settings.WebDAV.Password)
	if len(s.data.Accounts) > 0 {
		diskData.Accounts = make([]services.AccountProfile, len(s.data.Accounts))
		copy(diskData.Accounts, s.data.Accounts)
		for i := range diskData.Accounts {
			diskData.Accounts[i].Session.Token = protectSecret(diskData.Accounts[i].Session.Token)
			diskData.Accounts[i].Session.VipToken = protectSecret(diskData.Accounts[i].Session.VipToken)
			diskData.Accounts[i].Session.T1 = protectSecret(diskData.Accounts[i].Session.T1)
		}
	}
	raw, err := json.MarshalIndent(diskData, "", "  ")
	if err != nil {
		return
	}
	tmp := s.path + ".tmp"
	if os.WriteFile(tmp, raw, 0600) == nil {
		if os.Rename(tmp, s.path) != nil {
			_ = os.Remove(tmp)
		}
	}
}

func (s *Store) Settings() AppSettings {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.data.Settings
}

func (s *Store) UpdateSettings(fn func(*AppSettings)) AppSettings {
	s.mu.Lock()
	defer s.mu.Unlock()
	fn(&s.data.Settings)
	s.saveLocked()
	return s.data.Settings
}

func (s *Store) Accounts() []services.AccountProfile {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]services.AccountProfile(nil), s.data.Accounts...)
}

func (s *Store) UpsertAccount(acc services.AccountProfile) []services.AccountProfile {
	s.mu.Lock()
	defer s.mu.Unlock()
	if acc.UserID == "" || acc.UserID == "0" {
		return append([]services.AccountProfile(nil), s.data.Accounts...)
	}
	found := false
	for i := range s.data.Accounts {
		if s.data.Accounts[i].UserID == acc.UserID {
			s.data.Accounts[i] = acc
			found = true
			break
		}
	}
	if !found {
		s.data.Accounts = append([]services.AccountProfile{acc}, s.data.Accounts...)
	}
	s.saveLocked()
	return append([]services.AccountProfile(nil), s.data.Accounts...)
}

func (s *Store) RemoveAccount(userid string) []services.AccountProfile {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]services.AccountProfile, 0, len(s.data.Accounts))
	for _, a := range s.data.Accounts {
		if a.UserID != userid {
			out = append(out, a)
		}
	}
	s.data.Accounts = out
	s.saveLocked()
	return append([]services.AccountProfile(nil), s.data.Accounts...)
}

func (s *Store) AddSearchHistory(kw string) []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if kw == "" {
		return append([]string(nil), s.data.SearchHistory...)
	}
	next := []string{kw}
	for _, existing := range s.data.SearchHistory {
		if existing != kw {
			next = append(next, existing)
		}
		if len(next) >= 20 {
			break
		}
	}
	s.data.SearchHistory = next
	s.saveLocked()
	return append([]string(nil), s.data.SearchHistory...)
}

func (s *Store) SearchHistory() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]string(nil), s.data.SearchHistory...)
}

func (s *Store) ClearSearchHistory() {
	s.mu.Lock()
	s.data.SearchHistory = nil
	s.saveLocked()
	s.mu.Unlock()
}

func (s *Store) RecordPlay(t audio.Track) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now().UnixMilli()
	next := []HistoryEntry{{Track: t, PlayedAt: now}}
	for _, h := range s.data.PlayHistory {
		if (t.Hash != "" && h.Track.Hash == t.Hash) || (t.ID != "" && h.Track.ID == t.ID) {
			continue
		}
		next = append(next, h)
		if len(next) >= 200 {
			break
		}
	}
	s.data.PlayHistory = next
	s.data.Stats.TotalPlays++
	if s.data.Stats.FirstPlayUnix == 0 {
		s.data.Stats.FirstPlayUnix = now
	}
	if t.Artist != "" {
		s.data.Stats.ArtistPlayCount[t.Artist]++
	}
	if t.Title != "" {
		s.data.Stats.SongPlayCount[t.Title]++
	}
	s.saveLocked()
}

func (s *Store) AddListenTime(ms int64) {
	if ms <= 0 {
		return
	}
	s.mu.Lock()
	s.data.Stats.TotalListenMs += ms
	s.saveLocked()
	s.mu.Unlock()
}

func (s *Store) PlayHistory() []HistoryEntry {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]HistoryEntry(nil), s.data.PlayHistory...)
}

func (s *Store) ClearPlayHistory() {
	s.mu.Lock()
	s.data.PlayHistory = nil
	s.saveLocked()
	s.mu.Unlock()
}

func (s *Store) StatsView() PlaybackStatsView {
	s.mu.RLock()
	defer s.mu.RUnlock()
	topN := func(m map[string]int, limit int) []RankItem {
		out := make([]RankItem, 0, len(m))
		for k, v := range m {
			out = append(out, RankItem{Name: k, Count: v})
		}
		sort.Slice(out, func(i, j int) bool { return out[i].Count > out[j].Count })
		if len(out) > limit {
			out = out[:limit]
		}
		return out
	}
	return PlaybackStatsView{
		TotalPlays:    s.data.Stats.TotalPlays,
		TotalListenMs: s.data.Stats.TotalListenMs,
		FirstPlayUnix: s.data.Stats.FirstPlayUnix,
		TopArtists:    topN(s.data.Stats.ArtistPlayCount, 10),
		TopSongs:      topN(s.data.Stats.SongPlayCount, 10),
	}
}

func (s *Store) ToggleFavorite(t audio.Track) (bool, []audio.Track) {
	s.mu.Lock()
	defer s.mu.Unlock()
	key := t.Hash
	if key == "" {
		key = t.ID
	}
	for i, f := range s.data.Favorites {
		fk := f.Hash
		if fk == "" {
			fk = f.ID
		}
		if fk == key {
			s.data.Favorites = append(s.data.Favorites[:i], s.data.Favorites[i+1:]...)
			s.saveLocked()
			return false, append([]audio.Track(nil), s.data.Favorites...)
		}
	}
	s.data.Favorites = append([]audio.Track{t}, s.data.Favorites...)
	s.saveLocked()
	return true, append([]audio.Track(nil), s.data.Favorites...)
}

func (s *Store) Favorites() []audio.Track {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]audio.Track(nil), s.data.Favorites...)
}

func (s *Store) VipClaim() VipClaimState {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.data.VipClaim
}

func (s *Store) SetVipClaim(st VipClaimState) {
	s.mu.Lock()
	s.data.VipClaim = st
	s.saveLocked()
	s.mu.Unlock()
}

func (s *Store) SaveQueueSnapshot(queue []audio.Track, idx int, posMs int64) {
	s.SavePlaybackSnapshot(queue, idx, posMs, s.data.SavedMode)
}

func (s *Store) SavePlaybackSnapshot(queue []audio.Track, idx int, posMs int64, mode audio.PlayMode) {
	const maxSavedQueue = 500
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(queue) > maxSavedQueue {
		start := 0
		if idx >= maxSavedQueue {
			start = idx - maxSavedQueue/2
			if start+maxSavedQueue > len(queue) {
				start = len(queue) - maxSavedQueue
			}
			if start < 0 {
				start = 0
			}
			idx -= start
		}
		queue = queue[start : start+maxSavedQueue]
	}
	if len(queue) == 0 {
		idx = -1
		posMs = 0
	} else {
		if idx < 0 || idx >= len(queue) {
			idx = 0
		}
		if posMs < 0 {
			posMs = 0
		}
	}
	s.data.SavedQueue = append([]audio.Track(nil), queue...)
	s.data.SavedIndex = idx
	s.data.SavedPosMs = posMs
	if mode != "" {
		s.data.SavedMode = mode
	}
	s.saveLocked()
}

func (s *Store) SavedQueueSnapshot() ([]audio.Track, int, int64) {
	q, idx, pos, _ := s.SavedPlaybackSnapshot()
	return q, idx, pos
}

func (s *Store) SavedPlaybackSnapshot() ([]audio.Track, int, int64, audio.PlayMode) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]audio.Track(nil), s.data.SavedQueue...), s.data.SavedIndex, s.data.SavedPosMs, s.data.SavedMode
}
