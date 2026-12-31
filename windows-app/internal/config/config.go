package config

import (
	"os"
	"path/filepath"
	"runtime"
	"time"
)

const (
	AppName        = "易格音乐"
	AppNameEn      = "ECellsMusic"
	AppVersion     = "2.3.0"
	AppVersionCode = 2003000

	KugouUserAgent  = "Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi"
	NetEaseReferer  = "https://music.163.com/"
	NetEaseUA       = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
	NetEaseApiBase  = "https://wyy.music.api.hoilai.cn"

	CacheDirName     = "shiyin_cache"
	DownloadDirName  = "shiyin_downloads"
	PlayCacheDirName = "shiyin_play_cache"
	ImageCacheSubDir = "image"

	PlayCacheMaxBytes     = 300 * 1024 * 1024
	ImageDiskMaxBytes     = 200 * 1024 * 1024
	ImageMemMaxCount      = 300
	MaxConcurrentDLs      = 3
	DownloadChunkThreads  = 4
	DownloadChunkMinBytes = 2 * 1024 * 1024

	HomeCacheTTL       = 30 * time.Minute
	PlaylistDetailTTL  = 24 * time.Hour
	RequestTimeout     = 15 * time.Second

	GitHubRepoOwner       = "e-cells"
	GitHubRepoName        = "E-cells-Music"
	GitHubRepoURL         = "https://github.com/e-cells/E-cells-Music"
	GitHubReleasesListURL = "https://api.github.com/repos/e-cells/E-cells-Music/releases?per_page=30"
	GitHubReleasesAtomURL = "https://github.com/e-cells/E-cells-Music/releases.atom"
	GitHubReleasesLatest  = "https://github.com/e-cells/E-cells-Music/releases/latest"
	GitHubUpdateUA        = "ECellsMusic-Windows/" + AppVersion
)

// ArchLabel returns the standardized release architecture tag: x86, x64, or arm64.
func ArchLabel() string {
	switch runtime.GOARCH {
	case "386":
		return "x86"
	case "amd64":
		return "x64"
	case "arm64":
		return "arm64"
	default:
		return runtime.GOARCH
	}
}

// AppPaths holds all resolved runtime directories.
type AppPaths struct {
	DataDir      string
	CacheDir     string
	ImageDir     string
	PlayCacheDir string
	DownloadDir  string
	LogDir       string
}

// ResolvePaths initializes and returns the application directory layout.
// Supports portable mode if a `portable.flag` file exists next to the executable.
func ResolvePaths() (*AppPaths, error) {
	baseDir := ""
	if exe, err := os.Executable(); err == nil {
		exeDir := filepath.Dir(exe)
		if _, statErr := os.Stat(filepath.Join(exeDir, "portable.flag")); statErr == nil {
			baseDir = filepath.Join(exeDir, "data")
		}
	}
	if baseDir == "" {
		appData := os.Getenv("APPDATA")
		if appData == "" {
			home, _ := os.UserHomeDir()
			appData = filepath.Join(home, "AppData", "Roaming")
		}
		baseDir = filepath.Join(appData, AppNameEn)
	}

	homeDir, _ := os.UserHomeDir()
	defaultDL := filepath.Join(homeDir, "Downloads", DownloadDirName)
	if homeDir == "" {
		defaultDL = filepath.Join(baseDir, DownloadDirName)
	}

	p := &AppPaths{
		DataDir:      baseDir,
		CacheDir:     filepath.Join(baseDir, CacheDirName),
		ImageDir:     filepath.Join(baseDir, CacheDirName, ImageCacheSubDir),
		PlayCacheDir: filepath.Join(baseDir, PlayCacheDirName),
		DownloadDir:  defaultDL,
		LogDir:       filepath.Join(baseDir, "logs"),
	}
	for _, dir := range []string{p.DataDir, p.CacheDir, p.ImageDir, p.PlayCacheDir, p.LogDir} {
		if err := os.MkdirAll(dir, 0755); err != nil {
			return nil, err
		}
	}
	return p, nil
}
