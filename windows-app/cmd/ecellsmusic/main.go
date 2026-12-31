//go:build windows

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"time"

	"golang.org/x/sys/windows"

	"ecellsmusic/internal/config"
	"ecellsmusic/internal/covercache"
	"ecellsmusic/internal/kugou"
	"ecellsmusic/internal/server"
	"ecellsmusic/internal/services"
	"ecellsmusic/internal/storage"
	"ecellsmusic/internal/win32"
)

func main() {
	mutex, ok := win32.AcquireSingleInstance("Local\\ECellsMusicWindowsSingleInstance", "ECellsMusicMainWindow")
	if !ok {
		return
	}
	defer func() {
		if mutex != 0 {
			_ = windows.CloseHandle(mutex)
		}
	}()

	paths, err := config.ResolvePaths()
	if err != nil {
		fmt.Fprintf(os.Stderr, "init paths failed: %v\n", err)
		os.Exit(1)
	}

	// Redirect stderr to persistent crash.log so any panic/runtime error is captured even under -H=windowsgui
	if logFile, lerr := os.OpenFile(filepath.Join(paths.DataDir, "crash.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0644); lerr == nil {
		if info, serr := logFile.Stat(); serr == nil && info.Size() > 1024*1024 {
			_ = logFile.Truncate(0)
			_, _ = logFile.Seek(0, 0)
		}
		_, _ = fmt.Fprintf(logFile, "\n--- Launch %s ---\n", time.Now().Format(time.RFC3339))
		os.Stderr = logFile
		_ = windows.SetStdHandle(windows.STD_ERROR_HANDLE, windows.Handle(logFile.Fd()))
	}

	store := storage.NewStore(paths.DataDir, paths.DownloadDir)
	engine := services.NewEngine(paths.DataDir)
	covers := covercache.NewCache(paths.ImageDir)

	dlCfg := store.Settings().DesktopLyrics
	lyricsWin := win32.NewLyricsOverlay(win32.LyricsStyle{
		Enabled:       dlCfg.Enabled,
		Locked:        dlCfg.Locked,
		DualLine:      dlCfg.DualLine,
		FontSize:      dlCfg.FontSize,
		FontFamily:    dlCfg.FontFamily,
		ActiveColor:   dlCfg.ActiveColor,
		InactiveColor: dlCfg.InactiveColor,
		OutlineColor:  dlCfg.OutlineColor,
		Opacity:       dlCfg.Opacity,
	})

	apiToken := kugou.RandomHex32()
	srv := server.NewAppServer(paths, apiToken, engine, store, covers, lyricsWin)
	appURL, err := srv.Start()
	if err != nil {
		fmt.Fprintf(os.Stderr, "start local server failed: %v\n", err)
		os.Exit(1)
	}

	wvUserData := filepath.Join(paths.CacheDir, "webview2_profile")
	mw := win32.NewMainWindow(appURL, wvUserData, win32.HostCallbacks{
		OnPlayPause:  func() { srv.Player().TogglePlayPause() },
		OnNext:       func() { _ = srv.Player().Next() },
		OnPrev:       func() { _ = srv.Player().Prev() },
		OnToggleLrc:  func() { srv.ToggleDesktopLyrics() },
		OnToggleLock: func() { srv.ToggleDesktopLyricsLock() },
		GetLyricsInfo: func() (bool, bool) {
			st := lyricsWin.Style()
			return st.Enabled, st.Locked
		},
		CloseToTray: func() bool {
			return store.Settings().CloseToTray
		},
		OnMaximizeChange: func(maximized bool) {
			srv.BroadcastWindowState(maximized)
		},
		OnQuit: func() {
			srv.Shutdown()
		},
	})
	srv.SetMainWindow(mw)

	if err := mw.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "window run failed: %v\n", err)
		srv.Shutdown()
		os.Exit(1)
	}
	srv.Shutdown()
	os.Exit(0)
}
