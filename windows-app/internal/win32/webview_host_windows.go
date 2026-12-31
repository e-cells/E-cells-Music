//go:build windows

package win32

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Pure-Go WebView2 host window (zero CGO, zero external DLL bundled).
// Dynamically loads system Edge WebView2 EmbeddedBrowserWebView.dll (Win7 v109 ~ Win11)
// and transparently falls back to chromeless browser app mode if absent on Win7.

type HostCallbacks struct {
	OnPlayPause      func()
	OnNext           func()
	OnPrev           func()
	OnToggleLrc      func()
	OnToggleLock     func()
	GetLyricsInfo    func() (enabled bool, locked bool)
	CloseToTray      func() bool
	OnMaximizeChange func(maximized bool)
	OnQuit           func()
}

type MainWindow struct {
	mu            sync.Mutex
	hwnd          uintptr
	controller    *comObj
	webview       *comObj
	controllerPtr uintptr
	webviewPtr    uintptr
	url           string
	userDataDir   string
	cb            HostCallbacks
	browserOnly     bool
	maximized       bool
	fullscreen      bool
	fsPrevMaximized bool
	fsPrevRect      rect
	quitting        bool

	// Keep COM callbacks and UTF-16 buffers alive for the lifetime of MainWindow
	// so Go's GC never collects pointers passed to WebView2's asynchronous C++ runtime.
	envH             *envHandler
	ctrlH            *ctrlHandler
	userDataU16      *uint16
	browserFolderU16 *uint16
	urlU16           *uint16
}

type comVtbl struct{ m [64]uintptr }
type comObj struct{ vtbl *comVtbl }

// COM callback helper objects (IUnknown + Invoke)
type envHandler struct {
	vtbl *comVtbl
	mw   *MainWindow
}

type ctrlHandler struct {
	vtbl *comVtbl
	mw   *MainWindow
}

const (
	sOK          = 0
	eNoInterface = 0x80004002
	ePointer     = 0x80004003
)

var (
	iidIUnknown = windows.GUID{
		Data1: 0x00000000,
		Data2: 0x0000,
		Data3: 0x0000,
		Data4: [8]byte{0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46},
	}
	// ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler: {4E8A3389-C9D8-4BD2-B6B5-124FEE6CC14D}
	iidEnvCompletedHandler = windows.GUID{
		Data1: 0x4E8A3389,
		Data2: 0xC9D8,
		Data3: 0x4BD2,
		Data4: [8]byte{0xB6, 0xB5, 0x12, 0x4F, 0xEE, 0x6C, 0xC1, 0x4D},
	}
	// ICoreWebView2CreateCoreWebView2ControllerCompletedHandler: {6C4819F3-C9B7-4260-8127-C9F5BDE7F68C}
	iidCtrlCompletedHandler = windows.GUID{
		Data1: 0x6C4819F3,
		Data2: 0xC9B7,
		Data3: 0x4260,
		Data4: [8]byte{0x81, 0x27, 0xC9, 0xF5, 0xBD, 0xE7, 0xF6, 0x8C},
	}

	mainWinMu sync.Mutex
	mainWin   *MainWindow

	envVtbl  comVtbl
	ctrlVtbl comVtbl
	vtblOnce sync.Once

	procRtlMoveMemory = modKernel32.NewProc("RtlMoveMemory")
)

func readComVtbl(objPtr uintptr) comVtbl {
	var vtblPtr uintptr
	_, _, _ = procRtlMoveMemory.Call(uintptr(unsafe.Pointer(&vtblPtr)), objPtr, unsafe.Sizeof(vtblPtr))
	var vtbl comVtbl
	if vtblPtr != 0 {
		_, _, _ = procRtlMoveMemory.Call(uintptr(unsafe.Pointer(&vtbl)), vtblPtr, unsafe.Sizeof(vtbl))
	}
	return vtbl
}

func queryInterface(this, riid, ppv uintptr, target windows.GUID) uintptr {
	if ppv == 0 {
		return ePointer
	}
	if riid != 0 {
		var g windows.GUID
		_, _, _ = procRtlMoveMemory.Call(uintptr(unsafe.Pointer(&g)), riid, unsafe.Sizeof(g))
		if g == iidIUnknown || g == target {
			_, _, _ = procRtlMoveMemory.Call(ppv, uintptr(unsafe.Pointer(&this)), unsafe.Sizeof(this))
			return sOK
		}
	}
	var zero uintptr
	_, _, _ = procRtlMoveMemory.Call(ppv, uintptr(unsafe.Pointer(&zero)), unsafe.Sizeof(zero))
	return eNoInterface
}

func initWebViewVtbls() {
	vtblOnce.Do(func() {
		addRef := syscall.NewCallback(func(this uintptr) uintptr { return 1 })
		release := syscall.NewCallback(func(this uintptr) uintptr { return 1 })

		envVtbl.m[0] = syscall.NewCallback(func(this, riid, ppv uintptr) uintptr {
			return queryInterface(this, riid, ppv, iidEnvCompletedHandler)
		})
		envVtbl.m[1] = addRef
		envVtbl.m[2] = release
		envVtbl.m[3] = syscall.NewCallback(onEnvCompleted)

		ctrlVtbl.m[0] = syscall.NewCallback(func(this, riid, ppv uintptr) uintptr {
			return queryInterface(this, riid, ppv, iidCtrlCompletedHandler)
		})
		ctrlVtbl.m[1] = addRef
		ctrlVtbl.m[2] = release
		ctrlVtbl.m[3] = syscall.NewCallback(onControllerCompleted)
	})
}

func (mw *MainWindow) fallbackToBrowserMode() {
	mw.mu.Lock()
	if mw.browserOnly {
		mw.mu.Unlock()
		return
	}
	mw.browserOnly = true
	hwnd := mw.hwnd
	appURL := mw.url
	mw.mu.Unlock()
	if hwnd != 0 {
		_, _, _ = procShowWindow.Call(hwnd, swHide)
	}
	_ = LaunchBrowserAppMode(appURL)
}

func onEnvCompleted(this, hr, envPtr uintptr) uintptr {
	mainWinMu.Lock()
	mw := mainWin
	mainWinMu.Unlock()
	if mw == nil {
		return 0
	}
	if int32(hr) < 0 || envPtr == 0 {
		mw.fallbackToBrowserMode()
		return 0
	}
	vtbl := readComVtbl(envPtr)
	if vtbl.m[3] == 0 {
		mw.fallbackToBrowserMode()
		return 0
	}
	ch := &ctrlHandler{vtbl: &ctrlVtbl, mw: mw}
	mw.mu.Lock()
	mw.ctrlH = ch
	hwnd := mw.hwnd
	mw.mu.Unlock()
	// ICoreWebView2Environment::CreateCoreWebView2Controller (vtable index 3)
	r, _, _ := syscall.SyscallN(vtbl.m[3], envPtr, hwnd, uintptr(unsafe.Pointer(ch)))
	if int32(r) < 0 {
		mw.fallbackToBrowserMode()
	}
	return 0
}

func onControllerCompleted(this, hr, ctrlPtr uintptr) uintptr {
	mainWinMu.Lock()
	mw := mainWin
	mainWinMu.Unlock()
	if mw == nil {
		return 0
	}
	if int32(hr) < 0 || ctrlPtr == 0 {
		mw.fallbackToBrowserMode()
		return 0
	}
	ctrlVtblVal := readComVtbl(ctrlPtr)
	// AddRef so controller stays alive after Invoke returns
	_, _, _ = syscall.SyscallN(ctrlVtblVal.m[1], ctrlPtr)

	var wvPtr uintptr
	// ICoreWebView2Controller::get_CoreWebView2 (vtable index 25) already AddRefs wvPtr per COM rules
	_, _, _ = syscall.SyscallN(ctrlVtblVal.m[25], ctrlPtr, uintptr(unsafe.Pointer(&wvPtr)))
	if wvPtr == 0 {
		_, _, _ = syscall.SyscallN(ctrlVtblVal.m[2], ctrlPtr)
		mw.fallbackToBrowserMode()
		return 0
	}
	wvVtblVal := readComVtbl(wvPtr)
	u16 := utf16Ptr(mw.url)
	mw.mu.Lock()
	mw.controller = &comObj{vtbl: &ctrlVtblVal}
	mw.webview = &comObj{vtbl: &wvVtblVal}
	mw.controllerPtr = ctrlPtr
	mw.webviewPtr = wvPtr
	mw.urlU16 = u16
	mw.mu.Unlock()
	mw.resizeWebView()
	// ICoreWebView2::Navigate (vtable index 5)
	_, _, _ = syscall.SyscallN(wvVtblVal.m[5], wvPtr, uintptr(unsafe.Pointer(u16)))
	// ICoreWebView2Controller::put_IsVisible (vtable index 4)
	_, _, _ = syscall.SyscallN(ctrlVtblVal.m[4], ctrlPtr, 1)
	return 0
}

func NewMainWindow(appURL, userDataDir string, cb HostCallbacks) *MainWindow {
	return &MainWindow{
		url:         appURL,
		userDataDir: userDataDir,
		cb:          cb,
	}
}

func (mw *MainWindow) resizeWebView() {
	mw.mu.Lock()
	ctrl := mw.controller
	ctrlPtr := mw.controllerPtr
	hwnd := mw.hwnd
	mw.mu.Unlock()
	if ctrl == nil || ctrlPtr == 0 || hwnd == 0 {
		return
	}
	var rc rect
	_, _, _ = procGetClientRect.Call(hwnd, uintptr(unsafe.Pointer(&rc)))
	// ICoreWebView2Controller::put_Bounds (vtable index 6)
	switch runtime.GOARCH {
	case "amd64":
		// Windows x64 ABI: 16-byte struct RECT is passed by pointer in RDX.
		_, _, _ = syscall.SyscallN(ctrl.vtbl.m[6], ctrlPtr, uintptr(unsafe.Pointer(&rc)))
	case "arm64":
		// Windows ARM64 ABI (AAPCS64): 16-byte integer struct RECT is passed in two 64-bit registers (X1, X2).
		lo := uint64(uint32(rc.Left)) | (uint64(uint32(rc.Top)) << 32)
		hi := uint64(uint32(rc.Right)) | (uint64(uint32(rc.Bottom)) << 32)
		_, _, _ = syscall.SyscallN(ctrl.vtbl.m[6], ctrlPtr, uintptr(lo), uintptr(hi))
	default:
		// Windows x86 stdcall: 16-byte struct RECT is pushed as 4 DWORDs on stack.
		_, _, _ = syscall.SyscallN(ctrl.vtbl.m[6], ctrlPtr, uintptr(rc.Left), uintptr(rc.Top), uintptr(rc.Right), uintptr(rc.Bottom))
	}
}

func (mw *MainWindow) cleanupWebView() {
	mw.mu.Lock()
	ctrl := mw.controller
	ctrlPtr := mw.controllerPtr
	wv := mw.webview
	wvPtr := mw.webviewPtr
	mw.controller = nil
	mw.controllerPtr = 0
	mw.webview = nil
	mw.webviewPtr = 0
	mw.mu.Unlock()

	if wv != nil && wvPtr != 0 && wv.vtbl != nil && wv.vtbl.m[2] != 0 {
		_, _, _ = syscall.SyscallN(wv.vtbl.m[2], wvPtr) // Release
	}
	if ctrl != nil && ctrlPtr != 0 && ctrl.vtbl != nil {
		if ctrl.vtbl.m[24] != 0 {
			_, _, _ = syscall.SyscallN(ctrl.vtbl.m[24], ctrlPtr) // ICoreWebView2Controller::Close
		}
		if ctrl.vtbl.m[2] != 0 {
			_, _, _ = syscall.SyscallN(ctrl.vtbl.m[2], ctrlPtr) // Release
		}
	}
}

// Run blocks on the Win32 UI message loop until the user exits.
func (mw *MainWindow) Run() error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	EnableDPIAwareness()
	ole32 := windows.NewLazySystemDLL("ole32.dll")
	hrCom, _, _ := ole32.NewProc("CoInitializeEx").Call(0, 2) // COINIT_APARTMENTTHREADED
	if hrCom == 0 || hrCom == 1 {
		defer ole32.NewProc("CoUninitialize").Call()
	}

	dllPath, _ := DetectWebView2DLL()
	if dllPath == "" {
		action := PromptWin7WebView2Fallback()
		switch action {
		case "install":
			OpenExternalURL("https://developer.microsoft.com/zh-cn/microsoft-edge/webview2/#download-section")
			return nil
		case "browser":
			mw.browserOnly = true
		default:
			return nil
		}
	}

	mainWinMu.Lock()
	mainWin = mw
	mainWinMu.Unlock()

	hInst, _, _ := procGetModuleHandleW.Call(0)
	cls := utf16Ptr("ECellsMusicMainWindow")
	icon, _, _ := procLoadIconW.Call(hInst, 1)
	if icon == 0 {
		icon, _, _ = procLoadIconW.Call(0, 32512)
	}
	cursor, _, _ := procLoadCursorW.Call(0, 32512)
	wc := wndClassExW{
		cbSize:        uint32(unsafe.Sizeof(wndClassExW{})),
		style:         0x0003,
		lpfnWndProc:   syscall.NewCallback(mainWndProc),
		hInstance:     hInst,
		hIcon:         icon,
		hIconSm:       icon,
		hCursor:       cursor,
		hbrBackground: 6, // COLOR_WINDOW+1
		lpszClassName: cls,
	}
	_, _, _ = procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	scrW, _, _ := procGetSystemMetrics.Call(0)
	scrH, _, _ := procGetSystemMetrics.Call(1)
	w := int32(1180)
	h := int32(760)
	if int32(scrW) < w {
		w = int32(scrW) - 40
	}
	if int32(scrH) < h {
		h = int32(scrH) - 60
	}
	x := (int32(scrW) - w) / 2
	y := (int32(scrH) - h) / 2

	hwnd, _, _ := procCreateWindowExW.Call(
		wsExAppWindow,
		uintptr(unsafe.Pointer(cls)),
		uintptr(unsafe.Pointer(utf16Ptr("易格音乐"))),
		wsOverlappedWindow,
		uintptr(x), uintptr(y), uintptr(w), uintptr(h),
		0, 0, hInst, 0,
	)
	if hwnd == 0 {
		return fmt.Errorf("CreateWindowExW failed")
	}
	mw.mu.Lock()
	mw.hwnd = hwnd
	browserOnly := mw.browserOnly
	mw.mu.Unlock()

	addTrayIcon(hwnd, "易格音乐 - 轻巧好听的桌面音乐播放器")
	registerGlobalHotkeys(hwnd)
	defer func() {
		mw.cleanupWebView()
		unregisterGlobalHotkeys(hwnd)
		removeTrayIcon(hwnd)
	}()

	if browserOnly {
		_ = LaunchBrowserAppMode(mw.url)
	} else {
		extendFrameForShadow(hwnd)
		_, _, _ = procSetWindowPos.Call(hwnd, 0, 0, 0, 0, 0, swpNoMove|swpNoSize|swpNoZOrder|swpFrameChanged)
		_, _, _ = procShowWindow.Call(hwnd, swShow)
		_, _, _ = procUpdateWindow.Call(hwnd)
		if err := mw.attachWebView2(dllPath); err != nil {
			// Seamless fallback if WebView2 init fails on legacy Win7
			mw.fallbackToBrowserMode()
		}
	}

	var m msg
	for {
		r, _, _ := procGetMessageW.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		_, _, _ = procTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		_, _, _ = procDispatchMessageW.Call(uintptr(unsafe.Pointer(&m)))
	}
	return nil
}

func (mw *MainWindow) attachWebView2(dllPath string) error {
	initWebViewVtbls()
	_ = os.MkdirAll(mw.userDataDir, 0755)

	userDataU16 := utf16Ptr(mw.userDataDir)
	handler := &envHandler{vtbl: &envVtbl, mw: mw}
	mw.mu.Lock()
	mw.envH = handler
	mw.userDataU16 = userDataU16
	mw.mu.Unlock()

	dll := windows.NewLazyDLL(dllPath)
	proc := dll.NewProc("CreateCoreWebView2EnvironmentWithOptions")
	if err := proc.Find(); err != nil {
		// EmbeddedBrowserWebView.dll exports CreateWebViewEnvironmentWithOptionsInternal
		proc = dll.NewProc("CreateWebViewEnvironmentWithOptionsInternal")
		if err2 := proc.Find(); err2 != nil {
			return err
		}
		// Internal signature: (bool checkRunning, int runtimeType, PCWSTR userDataFolder, IUnknown* opts, handler)
		hr, _, _ := proc.Call(
			1,
			0, // Evergreen runtime
			uintptr(unsafe.Pointer(userDataU16)),
			0,
			uintptr(unsafe.Pointer(handler)),
		)
		if int32(hr) < 0 {
			return fmt.Errorf("CreateWebViewEnvironmentWithOptionsInternal failed: 0x%x", uint32(hr))
		}
		return nil
	}

	browserFolder := ""
	if filepath.Base(dllPath) == "EmbeddedBrowserWebView.dll" {
		browserFolder = filepath.Dir(filepath.Dir(filepath.Dir(dllPath)))
	}
	var bfU16 *uint16
	if browserFolder != "" {
		bfU16 = utf16Ptr(browserFolder)
		mw.mu.Lock()
		mw.browserFolderU16 = bfU16
		mw.mu.Unlock()
	}
	hr, _, _ := proc.Call(
		uintptr(unsafe.Pointer(bfU16)),
		uintptr(unsafe.Pointer(userDataU16)),
		0,
		uintptr(unsafe.Pointer(handler)),
	)
	runtime.KeepAlive(bfU16)
	if int32(hr) < 0 {
		return fmt.Errorf("CreateCoreWebView2EnvironmentWithOptions failed: 0x%x", uint32(hr))
	}
	return nil
}

func (mw *MainWindow) Show() {
	mw.mu.Lock()
	browserOnly := mw.browserOnly
	hwnd := mw.hwnd
	appURL := mw.url
	mw.mu.Unlock()
	if browserOnly {
		_ = LaunchBrowserAppMode(appURL)
		return
	}
	if hwnd != 0 {
		_, _, _ = procShowWindow.Call(hwnd, swRestore)
		_, _, _ = procSetForegroundWindow.Call(hwnd)
	}
}

func (mw *MainWindow) Minimize() {
	mw.mu.Lock()
	browserOnly := mw.browserOnly
	hwnd := mw.hwnd
	mw.mu.Unlock()
	if hwnd != 0 && !browserOnly {
		_, _, _ = procShowWindow.Call(hwnd, swMinimize)
	}
}

func (mw *MainWindow) ToggleMaximize() {
	mw.mu.Lock()
	browserOnly := mw.browserOnly
	hwnd := mw.hwnd
	isFs := mw.fullscreen
	mw.mu.Unlock()
	if hwnd == 0 || browserOnly {
		return
	}
	if isFs {
		mw.SetFullscreen(false)
		return
	}
	zoomed, _, _ := procIsZoomed.Call(hwnd)
	if zoomed != 0 {
		_, _, _ = procShowWindow.Call(hwnd, swRestore)
	} else {
		_, _, _ = procShowWindow.Call(hwnd, swMaximize)
	}
}

func (mw *MainWindow) SetFullscreen(enable bool) {
	mw.mu.Lock()
	hwnd := mw.hwnd
	browserOnly := mw.browserOnly
	mw.mu.Unlock()
	if hwnd == 0 || browserOnly {
		return
	}
	var flag uintptr
	if enable {
		flag = 1
	}
	_, _, _ = procPostMessageW.Call(hwnd, wmSetFullscreen, flag, 0)
}

func (mw *MainWindow) IsBrowserOnly() bool {
	mw.mu.Lock()
	defer mw.mu.Unlock()
	return mw.browserOnly
}

func (mw *MainWindow) IsMaximized() bool {
	mw.mu.Lock()
	hwnd := mw.hwnd
	browserOnly := mw.browserOnly
	mw.mu.Unlock()
	if hwnd == 0 || browserOnly {
		return false
	}
	zoomed, _, _ := procIsZoomed.Call(hwnd)
	return zoomed != 0
}

func (mw *MainWindow) StartDrag() {
	mw.mu.Lock()
	hwnd := mw.hwnd
	browserOnly := mw.browserOnly
	mw.mu.Unlock()
	if hwnd != 0 && !browserOnly {
		_, _, _ = procPostMessageW.Call(hwnd, wmStartDrag, 0, 0)
	}
}

func (mw *MainWindow) StartResize(edge string) {
	mw.mu.Lock()
	hwnd := mw.hwnd
	browserOnly := mw.browserOnly
	mw.mu.Unlock()
	if hwnd == 0 || browserOnly {
		return
	}
	var ht uintptr
	switch edge {
	case "left":
		ht = htLeft
	case "right":
		ht = htRight
	case "top":
		ht = htTop
	case "bottom":
		ht = htBottom
	case "topleft":
		ht = htTopLeft
	case "topright":
		ht = htTopRight
	case "bottomleft":
		ht = htBottomLeft
	case "bottomright":
		ht = htBottomRight
	default:
		return
	}
	_, _, _ = procPostMessageW.Call(hwnd, wmStartResize, ht, 0)
}

func (mw *MainWindow) RequestClose() {
	mw.mu.Lock()
	hwnd := mw.hwnd
	mw.mu.Unlock()
	if hwnd != 0 {
		_, _, _ = procPostMessageW.Call(hwnd, wmClose, 0, 0)
	}
}

func (mw *MainWindow) Quit() {
	mw.mu.Lock()
	mw.quitting = true
	hwnd := mw.hwnd
	mw.mu.Unlock()
	if hwnd != 0 {
		_, _, _ = procPostMessageW.Call(hwnd, wmClose, 0, 0)
	}
}

func mainWndProc(hwnd uintptr, message uint32, wParam, lParam uintptr) uintptr {
	mainWinMu.Lock()
	mw := mainWin
	mainWinMu.Unlock()

	switch message {
	case wmNCCalcSize:
		// Remove native title bar while preserving Aero Snap, shadow & borderless maximize work-area alignment.
		if wParam != 0 {
			isFs := false
			if mw != nil {
				mw.mu.Lock()
				isFs = mw.fullscreen
				mw.mu.Unlock()
			}
			zoomed, _, _ := procIsZoomed.Call(hwnd)
			if !isFs && zoomed != 0 {
				mon, _, _ := procMonitorFromWindow.Call(hwnd, monitorDefaultToNearest)
				if mon != 0 {
					var mi monitorInfo
					mi.cbSize = uint32(unsafe.Sizeof(mi))
					if ok, _, _ := procGetMonitorInfoW.Call(mon, uintptr(unsafe.Pointer(&mi))); ok != 0 {
						// NCCALCSIZE_PARAMS.rgrc[0] is the first RECT at lParam
						_, _, _ = procRtlMoveMemory.Call(lParam, uintptr(unsafe.Pointer(&mi.rcWork)), unsafe.Sizeof(rect{}))
					}
				}
			}
			return 0
		}
		return 0
	case wmGetMinMaxInfo:
		if lParam != 0 {
			var mmi minMaxInfo
			_, _, _ = procRtlMoveMemory.Call(uintptr(unsafe.Pointer(&mmi)), lParam, unsafe.Sizeof(mmi))
			mmi.ptMinTrackSize.X = 920
			mmi.ptMinTrackSize.Y = 620
			mon, _, _ := procMonitorFromWindow.Call(hwnd, monitorDefaultToNearest)
			if mon != 0 {
				var mi monitorInfo
				mi.cbSize = uint32(unsafe.Sizeof(mi))
				if ok, _, _ := procGetMonitorInfoW.Call(mon, uintptr(unsafe.Pointer(&mi))); ok != 0 {
					mmi.ptMaxPosition.X = mi.rcWork.Left - mi.rcMonitor.Left
					mmi.ptMaxPosition.Y = mi.rcWork.Top - mi.rcMonitor.Top
					mmi.ptMaxSize.X = mi.rcWork.Right - mi.rcWork.Left
					mmi.ptMaxSize.Y = mi.rcWork.Bottom - mi.rcWork.Top
				}
			}
			_, _, _ = procRtlMoveMemory.Call(lParam, uintptr(unsafe.Pointer(&mmi)), unsafe.Sizeof(mmi))
		}
		return 0
	case wmStartDrag:
		_, _, _ = procReleaseCapture.Call()
		_, _, _ = procSendMessageW.Call(hwnd, wmNCLBtnDown, htCaption, 0)
		return 0
	case wmStartResize:
		if wParam >= htLeft && wParam <= htBottomRight {
			_, _, _ = procReleaseCapture.Call()
			_, _, _ = procSendMessageW.Call(hwnd, wmNCLBtnDown, wParam, 0)
		}
		return 0
	case wmSetFullscreen:
		if mw != nil {
			enable := wParam != 0
			mw.mu.Lock()
			currentlyFs := mw.fullscreen
			mw.mu.Unlock()
			if enable && !currentlyFs {
				zoomed, _, _ := procIsZoomed.Call(hwnd)
				prevMax := zoomed != 0
				var prevRect rect
				if !prevMax {
					_, _, _ = procGetWindowRect.Call(hwnd, uintptr(unsafe.Pointer(&prevRect)))
				}
				mw.mu.Lock()
				mw.fsPrevMaximized = prevMax
				if !prevMax {
					mw.fsPrevRect = prevRect
				}
				mw.fullscreen = true
				mw.mu.Unlock()
				if prevMax {
					_, _, _ = procShowWindow.Call(hwnd, swRestore)
				}
				mon, _, _ := procMonitorFromWindow.Call(hwnd, monitorDefaultToNearest)
				if mon != 0 {
					var mi monitorInfo
					mi.cbSize = uint32(unsafe.Sizeof(mi))
					if ok, _, _ := procGetMonitorInfoW.Call(mon, uintptr(unsafe.Pointer(&mi))); ok != 0 {
						r := mi.rcMonitor
						_, _, _ = procSetWindowPos.Call(
							hwnd, 0,
							uintptr(r.Left), uintptr(r.Top),
							uintptr(r.Right-r.Left), uintptr(r.Bottom-r.Top),
							swpFrameChanged|swpShowWindow,
						)
					}
				}
				mw.resizeWebView()
			} else if !enable && currentlyFs {
				mw.mu.Lock()
				mw.fullscreen = false
				prevMax := mw.fsPrevMaximized
				prevRect := mw.fsPrevRect
				mw.mu.Unlock()
				if prevMax {
					_, _, _ = procShowWindow.Call(hwnd, swMaximize)
				} else if prevRect.Right > prevRect.Left && prevRect.Bottom > prevRect.Top {
					_, _, _ = procSetWindowPos.Call(
						hwnd, 0,
						uintptr(prevRect.Left), uintptr(prevRect.Top),
						uintptr(prevRect.Right-prevRect.Left), uintptr(prevRect.Bottom-prevRect.Top),
						swpFrameChanged|swpShowWindow,
					)
				}
				mw.resizeWebView()
			}
		}
		return 0
	case wmShowWindow:
		if mw != nil {
			mw.Show()
		}
		return 0
	case wmSize:
		if mw != nil {
			mw.resizeWebView()
			zoomed, _, _ := procIsZoomed.Call(hwnd)
			isMax := zoomed != 0
			mw.mu.Lock()
			changed := mw.maximized != isMax
			mw.maximized = isMax
			cb := mw.cb.OnMaximizeChange
			mw.mu.Unlock()
			if changed && cb != nil {
				go cb(isMax)
			}
		}
		return 0
	case wmHotKey:
		if mw != nil {
			switch wParam {
			case hkPlayPause, hkMediaPP:
				if mw.cb.OnPlayPause != nil {
					go mw.cb.OnPlayPause()
				}
			case hkNext, hkMediaNext:
				if mw.cb.OnNext != nil {
					go mw.cb.OnNext()
				}
			case hkPrev, hkMediaPrev:
				if mw.cb.OnPrev != nil {
					go mw.cb.OnPrev()
				}
			case hkLyrics:
				if mw.cb.OnToggleLrc != nil {
					go mw.cb.OnToggleLrc()
				}
			}
		}
		return 0
	case wmTrayIcon:
		if mw != nil {
			switch uint32(lParam) {
			case wmLButtonDbl, wmLButtonUp:
				mw.Show()
			case wmRButtonUp:
				en, lk := false, false
				if mw.cb.GetLyricsInfo != nil {
					en, lk = mw.cb.GetLyricsInfo()
				}
				showTrayContextMenu(hwnd, en, lk)
			}
		}
		return 0
	case wmCommand:
		if mw != nil {
			switch wParam & 0xFFFF {
			case cmdTrayShow:
				mw.Show()
			case cmdTrayPlay:
				if mw.cb.OnPlayPause != nil {
					go mw.cb.OnPlayPause()
				}
			case cmdTrayPrev:
				if mw.cb.OnPrev != nil {
					go mw.cb.OnPrev()
				}
			case cmdTrayNext:
				if mw.cb.OnNext != nil {
					go mw.cb.OnNext()
				}
			case cmdTrayLyrics:
				if mw.cb.OnToggleLrc != nil {
					go mw.cb.OnToggleLrc()
				}
			case cmdTrayLock:
				if mw.cb.OnToggleLock != nil {
					go mw.cb.OnToggleLock()
				}
			case cmdTrayExit:
				mw.Quit()
			}
		}
		return 0
	case wmClose:
		if mw != nil {
			mw.mu.Lock()
			quitting := mw.quitting
			mw.mu.Unlock()
			if !quitting && mw.cb.CloseToTray != nil && mw.cb.CloseToTray() {
				_, _, _ = procShowWindow.Call(hwnd, swHide)
				return 0
			}
			_, _, _ = procShowWindow.Call(hwnd, swHide)
			removeTrayIcon(hwnd)
		}
		_, _, _ = procDestroyWindow.Call(hwnd)
		return 0
	case wmDestroy:
		if mw != nil {
			mw.cleanupWebView()
		}
		_, _, _ = procPostQuitMessage.Call(0)
		return 0
	}
	r, _, _ := procDefWindowProcW.Call(hwnd, uintptr(message), wParam, lParam)
	return r
}
