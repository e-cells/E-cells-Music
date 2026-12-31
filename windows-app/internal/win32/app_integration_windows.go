//go:build windows

package win32

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	modUser32   = windows.NewLazySystemDLL("user32.dll")
	modKernel32 = windows.NewLazySystemDLL("kernel32.dll")
	modShell32  = windows.NewLazySystemDLL("shell32.dll")
	modGdi32    = windows.NewLazySystemDLL("gdi32.dll")
	modDwmapi   = windows.NewLazySystemDLL("dwmapi.dll")

	procRegisterClassExW      = modUser32.NewProc("RegisterClassExW")
	procCreateWindowExW       = modUser32.NewProc("CreateWindowExW")
	procDefWindowProcW        = modUser32.NewProc("DefWindowProcW")
	procDestroyWindow         = modUser32.NewProc("DestroyWindow")
	procShowWindow            = modUser32.NewProc("ShowWindow")
	procUpdateWindow          = modUser32.NewProc("UpdateWindow")
	procSetForegroundWindow   = modUser32.NewProc("SetForegroundWindow")
	procGetMessageW           = modUser32.NewProc("GetMessageW")
	procTranslateMessage      = modUser32.NewProc("TranslateMessage")
	procDispatchMessageW      = modUser32.NewProc("DispatchMessageW")
	procPostQuitMessage       = modUser32.NewProc("PostQuitMessage")
	procPostMessageW          = modUser32.NewProc("PostMessageW")
	procGetClientRect         = modUser32.NewProc("GetClientRect")
	procGetWindowRect         = modUser32.NewProc("GetWindowRect")
	procSetWindowPos          = modUser32.NewProc("SetWindowPos")
	procMoveWindow            = modUser32.NewProc("MoveWindow")
	procGetSystemMetrics      = modUser32.NewProc("GetSystemMetrics")
	procMessageBoxW           = modUser32.NewProc("MessageBoxW")
	procLoadIconW             = modUser32.NewProc("LoadIconW")
	procLoadCursorW           = modUser32.NewProc("LoadCursorW")
	procCreatePopupMenu       = modUser32.NewProc("CreatePopupMenu")
	procAppendMenuW           = modUser32.NewProc("AppendMenuW")
	procTrackPopupMenu        = modUser32.NewProc("TrackPopupMenu")
	procDestroyMenu           = modUser32.NewProc("DestroyMenu")
	procGetCursorPos          = modUser32.NewProc("GetCursorPos")
	procRegisterHotKey        = modUser32.NewProc("RegisterHotKey")
	procUnregisterHotKey      = modUser32.NewProc("UnregisterHotKey")
	procSetWindowLongPtrW     = modUser32.NewProc("SetWindowLongW")
	procGetWindowLongPtrW     = modUser32.NewProc("GetWindowLongW")
	procReleaseCapture        = modUser32.NewProc("ReleaseCapture")
	procSendMessageW          = modUser32.NewProc("SendMessageW")
	procIsZoomed              = modUser32.NewProc("IsZoomed")
	procFindWindowW           = modUser32.NewProc("FindWindowW")
	procSetProcessDPIAware    = modUser32.NewProc("SetProcessDPIAware")
	procMonitorFromWindow     = modUser32.NewProc("MonitorFromWindow")
	procGetMonitorInfoW       = modUser32.NewProc("GetMonitorInfoW")
	procDwmExtendFrameInto    = modDwmapi.NewProc("DwmExtendFrameIntoClientArea")
	procGetModuleHandleW      = modKernel32.NewProc("GetModuleHandleW")
	procShellNotifyIconW      = modShell32.NewProc("Shell_NotifyIconW")
	procShellExecuteW         = modShell32.NewProc("ShellExecuteW")
	procSHBrowseForFolderW    = modShell32.NewProc("SHBrowseForFolderW")
	procSHGetPathFromIDListW  = modShell32.NewProc("SHGetPathFromIDListW")
	modOle32                  = windows.NewLazySystemDLL("ole32.dll")
	procCoTaskMemFree         = modOle32.NewProc("CoTaskMemFree")
	procCoInitializeEx        = modOle32.NewProc("CoInitializeEx")
	procCoUninitialize        = modOle32.NewProc("CoUninitialize")
)

const (
	wsOverlappedWindow = 0x00CF0000
	wsVisible          = 0x10000000
	wsPopup            = 0x80000000
	wsExLayered        = 0x00080000
	wsExTopmost        = 0x00000008
	wsExToolWindow     = 0x00000080
	wsExTransparent    = 0x00000020
	wsExAppWindow      = 0x00040000

	swShow      = 5
	swHide      = 0
	swMinimize  = 6
	swMaximize  = 3
	swRestore   = 9
	gwlExStyle  = ^uintptr(19) // -20

	wmDestroy       = 0x0002
	wmSize          = 0x0005
	wmClose         = 0x0010
	wmGetMinMaxInfo = 0x0024
	wmNCCalcSize    = 0x0083
	wmCommand       = 0x0111
	wmSysCommand    = 0x0112
	wmHotKey        = 0x0312
	wmApp           = 0x8000
	wmTrayIcon      = wmApp + 1
	wmShowWindow    = wmApp + 2
	wmStartDrag     = wmApp + 3
	wmStartResize   = wmApp + 4
	wmSetFullscreen = wmApp + 5
	wmLButtonDown   = 0x0201
	wmLButtonUp     = 0x0202
	wmRButtonUp     = 0x0205
	wmLButtonDbl    = 0x0203
	wmNCLBtnDown    = 0x00A1
	htCaption       = 2
	htLeft          = 10
	htRight         = 11
	htTop           = 12
	htTopLeft       = 13
	htTopRight      = 14
	htBottom        = 15
	htBottomLeft    = 16
	htBottomRight   = 17

	swpNoSize       = 0x0001
	swpNoMove       = 0x0002
	swpNoZOrder     = 0x0004
	swpFrameChanged = 0x0020
	swpShowWindow   = 0x0040

	monitorDefaultToNearest = 0x00000002

	nimAdd    = 0x00000000
	nimModify = 0x00000001
	nimDelete = 0x00000002
	nifMsg    = 0x00000001
	nifIcon   = 0x00000002
	nifTip    = 0x00000004

	mfString    = 0x00000000
	mfSeparator = 0x00000800
	tpmBottom   = 0x0020
	tpmLeft     = 0x0000

	mbYesNoCancel = 0x00000003
	mbIconInfo    = 0x00000040
	idYes         = 6
	idNo          = 7

	modAlt     = 0x0001
	modControl = 0x0002
	modShift   = 0x0004

	vkMediaNextTrack = 0xB0
	vkMediaPrevTrack = 0xB1
	vkMediaPlayPause = 0xB3
)

const (
	hkPlayPause = 1001
	hkNext      = 1002
	hkPrev      = 1003
	hkLyrics    = 1004
	hkMediaPP   = 1005
	hkMediaNext = 1006
	hkMediaPrev = 1007
)

const (
	cmdTrayShow   = 2001
	cmdTrayPlay   = 2002
	cmdTrayPrev   = 2003
	cmdTrayNext   = 2004
	cmdTrayLyrics = 2005
	cmdTrayLock   = 2006
	cmdTrayExit   = 2007
)

type point struct{ X, Y int32 }
type rect struct{ Left, Top, Right, Bottom int32 }

type minMaxInfo struct {
	ptReserved     point
	ptMaxSize      point
	ptMaxPosition  point
	ptMinTrackSize point
	ptMaxTrackSize point
}

type monitorInfo struct {
	cbSize    uint32
	rcMonitor rect
	rcWork    rect
	dwFlags   uint32
}

type dwmMargins struct {
	cxLeftWidth    int32
	cxRightWidth   int32
	cyTopHeight    int32
	cyBottomHeight int32
}

type wndClassExW struct {
	cbSize        uint32
	style         uint32
	lpfnWndProc   uintptr
	cbClsExtra    int32
	cbWndExtra    int32
	hInstance     uintptr
	hIcon         uintptr
	hCursor       uintptr
	hbrBackground uintptr
	lpszMenuName  *uint16
	lpszClassName *uint16
	hIconSm       uintptr
}

type msg struct {
	hwnd    uintptr
	message uint32
	wParam  uintptr
	lParam  uintptr
	time    uint32
	pt      point
}

type notifyIconDataW struct {
	cbSize           uint32
	hWnd             uintptr
	uID              uint32
	uFlags           uint32
	uCallbackMessage uint32
	hIcon            uintptr
	szTip            [128]uint16
	dwState          uint32
	dwStateMask      uint32
	szInfo           [256]uint16
	uVersion         uint32
	szInfoTitle      [64]uint16
	dwInfoFlags      uint32
	guidItem         windows.GUID
	hBalloonIcon     uintptr
}

func init() {
	// Ensure 64-bit SetWindowLongPtrW/GetWindowLongPtrW if present (Win7+ x64/arm64)
	if unsafe.Sizeof(uintptr(0)) == 8 {
		if p := modUser32.NewProc("SetWindowLongPtrW"); p.Find() == nil {
			procSetWindowLongPtrW = p
		}
		if p := modUser32.NewProc("GetWindowLongPtrW"); p.Find() == nil {
			procGetWindowLongPtrW = p
		}
	}
}

func utf16Ptr(s string) *uint16 {
	p, _ := windows.UTF16PtrFromString(s)
	return p
}

// EnableDPIAwareness enables crisp rendering on high-DPI displays (Win7+).
func EnableDPIAwareness() {
	// Try Win10 PerMonitorV2 dynamically; fall back to Win7 SetProcessDPIAware
	if p := modUser32.NewProc("SetProcessDpiAwarenessContext"); p.Find() == nil {
		// DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = (HANDLE)-4
		_, _, _ = p.Call(^uintptr(3))
		return
	}
	_, _, _ = procSetProcessDPIAware.Call()
}

// AcquireSingleInstance creates a named mutex; if already running, activates existing window and returns false.
func AcquireSingleInstance(name, windowClass string) (windows.Handle, bool) {
	m, err := windows.CreateMutex(nil, false, utf16Ptr(name))
	if err == windows.ERROR_ALREADY_EXISTS || err == windows.ERROR_ACCESS_DENIED {
		if hwnd, _, _ := procFindWindowW.Call(uintptr(unsafe.Pointer(utf16Ptr(windowClass))), 0); hwnd != 0 {
			_, _, _ = procPostMessageW.Call(hwnd, wmShowWindow, 0, 0)
			_, _, _ = procShowWindow.Call(hwnd, swShow)
			_, _, _ = procShowWindow.Call(hwnd, swRestore)
			_, _, _ = procSetForegroundWindow.Call(hwnd)
		}
		if m != 0 {
			_ = windows.CloseHandle(m)
		}
		return 0, false
	}
	return m, true
}

// SetLaunchAtStartup toggles HKCU\Software\Microsoft\Windows\CurrentVersion\Run.
func SetLaunchAtStartup(enabled bool) error {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Run`, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if !enabled {
		_ = k.DeleteValue("ECellsMusic")
		return nil
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	return k.SetStringValue("ECellsMusic", `"`+exe+`"`)
}

// OpenExternalURL opens an http(s) URL or local folder in Windows Explorer / default browser.
func OpenExternalURL(target string) {
	_, _, _ = procShellExecuteW.Call(
		0,
		uintptr(unsafe.Pointer(utf16Ptr("open"))),
		uintptr(unsafe.Pointer(utf16Ptr(target))),
		0, 0, swShow,
	)
}

// RevealFileInExplorer opens Windows Explorer and highlights the specified file.
func RevealFileInExplorer(filePath string) error {
	clean := filepath.Clean(filePath)
	if _, err := os.Stat(clean); err != nil {
		return err
	}
	cmd := exec.Command("explorer.exe")
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CmdLine:    `explorer.exe /select,"` + clean + `"`,
		HideWindow: true,
	}
	return cmd.Start()
}

func extendFrameForShadow(hwnd uintptr) {
	if procDwmExtendFrameInto.Find() != nil {
		return
	}
	m := dwmMargins{cyTopHeight: 1}
	_, _, _ = procDwmExtendFrameInto.Call(hwnd, uintptr(unsafe.Pointer(&m)))
}

// BrowseFolderDialog opens the classic Win32 folder picker (Win7 ~ Win11 compatible).
func BrowseFolderDialog(title string) string {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	hrCom, _, _ := procCoInitializeEx.Call(0, 2) // COINIT_APARTMENTTHREADED required by BIF_NEWDIALOGSTYLE
	if hrCom == 0 || hrCom == 1 {
		defer procCoUninitialize.Call()
	}
	type browseInfoW struct {
		hwndOwner      uintptr
		pidlRoot       uintptr
		pszDisplayName *uint16
		lpszTitle      *uint16
		ulFlags        uint32
		lpfn           uintptr
		lParam         uintptr
		iImage         int32
	}
	disp := make([]uint16, windows.MAX_PATH)
	bi := browseInfoW{
		pszDisplayName: &disp[0],
		lpszTitle:      utf16Ptr(title),
		ulFlags:        0x00000041, // BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE
	}
	pidl, _, _ := procSHBrowseForFolderW.Call(uintptr(unsafe.Pointer(&bi)))
	if pidl == 0 {
		return ""
	}
	defer procCoTaskMemFree.Call(pidl)
	pathBuf := make([]uint16, windows.MAX_PATH)
	ok, _, _ := procSHGetPathFromIDListW.Call(pidl, uintptr(unsafe.Pointer(&pathBuf[0])))
	if ok == 0 {
		return ""
	}
	return windows.UTF16ToString(pathBuf)
}

// DetectWebView2DLL locates Microsoft Edge WebView2 EmbeddedBrowserWebView.dll matching current GOARCH.
func DetectWebView2DLL() (dllPath string, version string) {
	// 1) Check bundled/adjacent WebView2Loader.dll first
	if exe, err := os.Executable(); err == nil {
		adj := filepath.Join(filepath.Dir(exe), "WebView2Loader.dll")
		if _, err := os.Stat(adj); err == nil {
			return adj, "loader"
		}
	}

	// 2) Probe Windows Registry for Evergreen WebView2 Runtime (supports Win7 v109 ~ Win11)
	regPaths := []struct {
		root registry.Key
		path string
	}{
		{registry.LOCAL_MACHINE, `SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}`},
		{registry.LOCAL_MACHINE, `SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}`},
		{registry.CURRENT_USER, `Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}`},
	}
	for _, rp := range regPaths {
		k, err := registry.OpenKey(rp.root, rp.path, registry.QUERY_VALUE)
		if err != nil {
			continue
		}
		pv, _, err := k.GetStringValue("pv")
		_ = k.Close()
		if err == nil && pv != "" && pv != "0.0.0.0" {
			version = pv
			break
		}
	}
	if version == "" {
		return "", ""
	}

	archFolder := "x64"
	switch runtime.GOARCH {
	case "386":
		archFolder = "x86"
	case "arm64":
		archFolder = "arm64"
	}

	roots := []string{
		os.Getenv("ProgramFiles(x86)"),
		os.Getenv("ProgramFiles"),
		os.Getenv("LocalAppData"),
	}
	for _, r := range roots {
		if r == "" {
			continue
		}
		cand := filepath.Join(r, "Microsoft", "EdgeWebView", "Application", version, "EBWebView", archFolder, "EmbeddedBrowserWebView.dll")
		if _, err := os.Stat(cand); err == nil {
			return cand, version
		}
	}
	return "", version
}

// LaunchBrowserAppMode opens the local UI in a chromeless browser app window (Win7 fallback).
func LaunchBrowserAppMode(appURL string) error {
	candidates := []string{
		filepath.Join(os.Getenv("ProgramFiles(x86)"), `Microsoft\Edge\Application\msedge.exe`),
		filepath.Join(os.Getenv("ProgramFiles"), `Microsoft\Edge\Application\msedge.exe`),
		filepath.Join(os.Getenv("ProgramFiles"), `Google\Chrome\Application\chrome.exe`),
		filepath.Join(os.Getenv("ProgramFiles(x86)"), `Google\Chrome\Application\chrome.exe`),
		filepath.Join(os.Getenv("LocalAppData"), `Google\Chrome\Application\chrome.exe`),
	}
	for _, bin := range candidates {
		if bin != "" && !strings.HasPrefix(bin, `\`) {
			if _, err := os.Stat(bin); err == nil {
				cmd := exec.Command(bin, "--app="+appURL, "--window-size=1180,760")
				if err := cmd.Start(); err == nil {
					return nil
				}
			}
		}
	}
	OpenExternalURL(appURL)
	return nil
}

// PromptWin7WebView2Fallback informs the user when WebView2 is missing on Win7.
// Returns "install", "browser", or "cancel".
func PromptWin7WebView2Fallback() string {
	text := "检测到当前系统未安装 Microsoft Edge WebView2 运行时（Windows 7 兼容最终版 v109）。\n\n" +
		"• 点击「是(Y)」：立即以浏览器应用窗口模式启动（所有音乐播放、音效、桌面歌词与托盘功能完整可用）\n" +
		"• 点击「否(N)」：打开微软官方 WebView2 v109 下载页安装后再启动\n" +
		"• 点击「取消」：退出程序"
	res, _, _ := procMessageBoxW.Call(
		0,
		uintptr(unsafe.Pointer(utf16Ptr(text))),
		uintptr(unsafe.Pointer(utf16Ptr("易格音乐 - 运行环境提示"))),
		mbYesNoCancel|mbIconInfo,
	)
	switch res {
	case idYes:
		return "browser"
	case idNo:
		return "install"
	default:
		return "cancel"
	}
}

func addTrayIcon(hwnd uintptr, tip string) {
	icon, _, _ := procLoadIconW.Call(0, 32512) // IDI_APPLICATION
	if hInst, _, _ := procGetModuleHandleW.Call(0); hInst != 0 {
		if appIcon, _, _ := procLoadIconW.Call(hInst, 1); appIcon != 0 {
			icon = appIcon
		}
	}
	var nid notifyIconDataW
	nid.cbSize = uint32(unsafe.Sizeof(nid))
	nid.hWnd = hwnd
	nid.uID = 1
	nid.uFlags = nifMsg | nifIcon | nifTip
	nid.uCallbackMessage = wmTrayIcon
	nid.hIcon = icon
	copy(nid.szTip[:], windows.StringToUTF16(tip))
	nid.szTip[len(nid.szTip)-1] = 0
	_, _, _ = procShellNotifyIconW.Call(nimAdd, uintptr(unsafe.Pointer(&nid)))
}

func removeTrayIcon(hwnd uintptr) {
	var nid notifyIconDataW
	nid.cbSize = uint32(unsafe.Sizeof(nid))
	nid.hWnd = hwnd
	nid.uID = 1
	_, _, _ = procShellNotifyIconW.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))
}

func showTrayContextMenu(hwnd uintptr, lyricsOn, lyricsLocked bool) {
	menu, _, _ := procCreatePopupMenu.Call()
	if menu == 0 {
		return
	}
	defer procDestroyMenu.Call(menu)

	addItem := func(id uintptr, label string) {
		_, _, _ = procAppendMenuW.Call(menu, mfString, id, uintptr(unsafe.Pointer(utf16Ptr(label))))
	}
	addItem(cmdTrayShow, "打开易格音乐")
	_, _, _ = procAppendMenuW.Call(menu, mfSeparator, 0, 0)
	addItem(cmdTrayPlay, "播放 / 暂停  (Ctrl+Alt+P)")
	addItem(cmdTrayPrev, "上一曲  (Ctrl+Alt+Left)")
	addItem(cmdTrayNext, "下一曲  (Ctrl+Alt+Right)")
	_, _, _ = procAppendMenuW.Call(menu, mfSeparator, 0, 0)
	lrcLabel := "开启桌面歌词  (Ctrl+Alt+L)"
	if lyricsOn {
		lrcLabel = "关闭桌面歌词  (Ctrl+Alt+L)"
	}
	addItem(cmdTrayLyrics, lrcLabel)
	lockLabel := "锁定桌面歌词（鼠标穿透）"
	if lyricsLocked {
		lockLabel = "解锁桌面歌词（允许拖动）"
	}
	addItem(cmdTrayLock, lockLabel)
	_, _, _ = procAppendMenuW.Call(menu, mfSeparator, 0, 0)
	addItem(cmdTrayExit, "退出易格音乐")

	var pt point
	_, _, _ = procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	_, _, _ = procSetForegroundWindow.Call(hwnd)
	_, _, _ = procTrackPopupMenu.Call(menu, tpmBottom|tpmLeft, uintptr(pt.X), uintptr(pt.Y), 0, hwnd, 0)
}

func registerGlobalHotkeys(hwnd uintptr) {
	_, _, _ = procRegisterHotKey.Call(hwnd, hkPlayPause, modControl|modAlt, 'P')
	_, _, _ = procRegisterHotKey.Call(hwnd, hkPrev, modControl|modAlt, 0x25) // VK_LEFT
	_, _, _ = procRegisterHotKey.Call(hwnd, hkNext, modControl|modAlt, 0x27) // VK_RIGHT
	_, _, _ = procRegisterHotKey.Call(hwnd, hkLyrics, modControl|modAlt, 'L')
	_, _, _ = procRegisterHotKey.Call(hwnd, hkMediaPP, 0, vkMediaPlayPause)
	_, _, _ = procRegisterHotKey.Call(hwnd, hkMediaNext, 0, vkMediaNextTrack)
	_, _, _ = procRegisterHotKey.Call(hwnd, hkMediaPrev, 0, vkMediaPrevTrack)
}

func unregisterGlobalHotkeys(hwnd uintptr) {
	for _, id := range []uintptr{hkPlayPause, hkPrev, hkNext, hkLyrics, hkMediaPP, hkMediaNext, hkMediaPrev} {
		_, _, _ = procUnregisterHotKey.Call(hwnd, id)
	}
}

// Keep fmt imported
var _ = fmt.Sprintf
