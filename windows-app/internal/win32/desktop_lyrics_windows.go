//go:build windows

package win32

import (
	"math"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Native Win32 Layered Desktop Lyrics Window using pure integer Win32 GDI + Premultiplied ARGB DIB compositing.
// Zero float32 FFI calls => 100% ABI-safe across x86 (32-bit), x64 (amd64), and ARM64 on Win7 SP1 ~ Win11.

var (
	procUpdateLayeredWindow   = modUser32.NewProc("UpdateLayeredWindow")
	procGetDC                 = modUser32.NewProc("GetDC")
	procReleaseDC             = modUser32.NewProc("ReleaseDC")
	procDrawTextW             = modUser32.NewProc("DrawTextW")
	procCreateCompatibleDC    = modGdi32.NewProc("CreateCompatibleDC")
	procDeleteDC              = modGdi32.NewProc("DeleteDC")
	procCreateDIBSection      = modGdi32.NewProc("CreateDIBSection")
	procSelectObject          = modGdi32.NewProc("SelectObject")
	procDeleteObject          = modGdi32.NewProc("DeleteObject")
	procCreateFontW           = modGdi32.NewProc("CreateFontW")
	procSetBkMode             = modGdi32.NewProc("SetBkMode")
	procSetTextColor          = modGdi32.NewProc("SetTextColor")
	procGetTextExtentPoint32W = modGdi32.NewProc("GetTextExtentPoint32W")
)

const (
	wmRedrawLyrics = wmApp + 20
	wmToggleLyrics = wmApp + 21
	wmApplyLock    = wmApp + 22

	dtCenter      = 0x00000001
	dtVCenter     = 0x00000004
	dtSingleLine  = 0x00000020
	dtNoPrefix    = 0x00000800
	dtEndEllipsis = 0x00008000

	fwBold             = 700
	defaultCharset     = 1
	antialiasedQuality = 4
	bkTransparent      = 1
)

type blendFunction struct {
	BlendOp             byte
	BlendFlags          byte
	SourceConstantAlpha byte
	AlphaFormat         byte
}

type bitmapInfoHeader struct {
	biSize          uint32
	biWidth         int32
	biHeight        int32
	biPlanes        uint16
	biBitCount      uint16
	biCompression   uint32
	biSizeImage     uint32
	biXPelsPerMeter int32
	biYPelsPerMeter int32
	biClrUsed       uint32
	biClrImportant  uint32
}

type sizeStruct struct {
	cx int32
	cy int32
}

type LyricsStyle struct {
	Enabled       bool
	Locked        bool
	DualLine      bool
	FontSize      int
	FontFamily    string
	ActiveColor   string
	InactiveColor string
	OutlineColor  string
	Opacity       float64
}

func normalizeLyricsStyle(st LyricsStyle) LyricsStyle {
	if st.FontSize < 12 {
		st.FontSize = 28
	} else if st.FontSize > 72 {
		st.FontSize = 72
	}
	if strings.TrimSpace(st.FontFamily) == "" {
		st.FontFamily = "Microsoft YaHei UI"
	}
	if st.Opacity <= 0 {
		st.Opacity = 0.95
	} else if st.Opacity > 1 {
		st.Opacity = 1
	}
	return st
}

type LyricsOverlay struct {
	mu       sync.RWMutex
	hwnd     uintptr
	ready    chan struct{}
	style    LyricsStyle
	line1    string
	line2    string
	progress float64 // 0..1 karaoke sweep for line1
	width    int32
	height   int32
}

var (
	lyricsInstMu sync.Mutex
	lyricsInst   *LyricsOverlay
)

func NewLyricsOverlay(style LyricsStyle) *LyricsOverlay {
	o := &LyricsOverlay{
		ready:  make(chan struct{}),
		style:  normalizeLyricsStyle(style),
		line1:  "易格音乐 · 听见好时光",
		width:  860,
		height: 120,
	}
	lyricsInstMu.Lock()
	lyricsInst = o
	lyricsInstMu.Unlock()
	go o.runThread()
	<-o.ready
	return o
}

func (o *LyricsOverlay) runThread() {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	hInst, _, _ := procGetModuleHandleW.Call(0)
	cls := utf16Ptr("ECellsDesktopLyricsClass")
	cursor, _, _ := procLoadCursorW.Call(0, 32512)
	wc := wndClassExW{
		cbSize:        uint32(unsafe.Sizeof(wndClassExW{})),
		lpfnWndProc:   syscall.NewCallback(lyricsWndProc),
		hInstance:     hInst,
		hCursor:       cursor,
		lpszClassName: cls,
	}
	_, _, _ = procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	scrW, _, _ := procGetSystemMetrics.Call(0)
	scrH, _, _ := procGetSystemMetrics.Call(1)
	x := (int32(scrW) - o.width) / 2
	y := int32(scrH) - o.height - 86
	if y < 40 {
		y = 40
	}

	exStyle := uintptr(wsExLayered | wsExTopmost | wsExToolWindow)
	if o.style.Locked {
		exStyle |= wsExTransparent
	}
	hwnd, _, _ := procCreateWindowExW.Call(
		exStyle,
		uintptr(unsafe.Pointer(cls)),
		uintptr(unsafe.Pointer(utf16Ptr("易格桌面歌词"))),
		wsPopup,
		uintptr(x), uintptr(y), uintptr(o.width), uintptr(o.height),
		0, 0, hInst, 0,
	)
	o.mu.Lock()
	o.hwnd = hwnd
	o.mu.Unlock()
	close(o.ready)
	if hwnd == 0 {
		return
	}

	if o.style.Enabled {
		o.render()
		_, _, _ = procShowWindow.Call(hwnd, swShow)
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
}

func lyricsWndProc(hwnd uintptr, message uint32, wParam, lParam uintptr) uintptr {
	lyricsInstMu.Lock()
	o := lyricsInst
	lyricsInstMu.Unlock()

	switch message {
	case wmLButtonDown:
		if o != nil {
			o.mu.RLock()
			locked := o.style.Locked
			o.mu.RUnlock()
			if !locked {
				_, _, _ = procReleaseCapture.Call()
				_, _, _ = procSendMessageW.Call(hwnd, wmNCLBtnDown, htCaption, 0)
				return 0
			}
		}
	case wmRedrawLyrics:
		if o != nil {
			o.render()
		}
		return 0
	case wmToggleLyrics:
		if o != nil {
			o.mu.RLock()
			en := o.style.Enabled
			o.mu.RUnlock()
			if en {
				o.render()
				_, _, _ = procShowWindow.Call(hwnd, swShow)
			} else {
				_, _, _ = procShowWindow.Call(hwnd, swHide)
			}
		}
		return 0
	case wmApplyLock:
		if o != nil {
			o.mu.RLock()
			locked := o.style.Locked
			o.mu.RUnlock()
			ex, _, _ := procGetWindowLongPtrW.Call(hwnd, gwlExStyle)
			if locked {
				ex |= wsExTransparent
			} else {
				ex &^= wsExTransparent
			}
			_, _, _ = procSetWindowLongPtrW.Call(hwnd, gwlExStyle, ex)
			o.render()
		}
		return 0
	case wmDestroy:
		_, _, _ = procPostQuitMessage.Call(0)
		return 0
	}
	r, _, _ := procDefWindowProcW.Call(hwnd, uintptr(message), wParam, lParam)
	return r
}

func (o *LyricsOverlay) SetLyrics(line1, line2 string, progress float64) {
	if progress < 0 {
		progress = 0
	} else if progress > 1 {
		progress = 1
	}
	o.mu.Lock()
	changed := o.line1 != line1 || o.line2 != line2 || math.Abs(o.progress-progress) >= 0.015
	o.line1 = line1
	o.line2 = line2
	o.progress = progress
	hwnd := o.hwnd
	enabled := o.style.Enabled
	o.mu.Unlock()
	if changed && enabled && hwnd != 0 {
		_, _, _ = procPostMessageW.Call(hwnd, wmRedrawLyrics, 0, 0)
	}
}

func (o *LyricsOverlay) UpdateStyle(st LyricsStyle) {
	st = normalizeLyricsStyle(st)
	o.mu.Lock()
	prevEn := o.style.Enabled
	prevLock := o.style.Locked
	o.style = st
	hwnd := o.hwnd
	o.mu.Unlock()
	if hwnd == 0 {
		return
	}
	if prevLock != st.Locked {
		_, _, _ = procPostMessageW.Call(hwnd, wmApplyLock, 0, 0)
	}
	if prevEn != st.Enabled {
		_, _, _ = procPostMessageW.Call(hwnd, wmToggleLyrics, 0, 0)
	} else if st.Enabled {
		_, _, _ = procPostMessageW.Call(hwnd, wmRedrawLyrics, 0, 0)
	}
}

func (o *LyricsOverlay) Style() LyricsStyle {
	o.mu.RLock()
	defer o.mu.RUnlock()
	return o.style
}

func (o *LyricsOverlay) Close() {
	o.mu.RLock()
	hwnd := o.hwnd
	o.mu.RUnlock()
	if hwnd != 0 {
		_, _, _ = procPostMessageW.Call(hwnd, wmClose, 0, 0)
	}
}

type rgbColor struct{ r, g, b byte }

func parseHexRGB(hexStr string, fallback rgbColor) rgbColor {
	s := strings.TrimPrefix(strings.TrimSpace(hexStr), "#")
	if len(s) != 6 {
		return fallback
	}
	v, err := strconv.ParseUint(s, 16, 32)
	if err != nil {
		return fallback
	}
	return rgbColor{
		r: byte((v >> 16) & 0xFF),
		g: byte((v >> 8) & 0xFF),
		b: byte(v & 0xFF),
	}
}

// blendPremul composites source (r,g,b,a) over premultiplied BGRA dst[off:off+4].
func blendPremul(dst []byte, off int, col rgbColor, a byte) {
	if a == 0 {
		return
	}
	sa := uint32(a)
	inv := 255 - sa
	sr := uint32(col.r) * sa / 255
	sg := uint32(col.g) * sa / 255
	sb := uint32(col.b) * sa / 255

	db := uint32(dst[off])
	dg := uint32(dst[off+1])
	dr := uint32(dst[off+2])
	da := uint32(dst[off+3])

	dst[off] = byte(sb + db*inv/255)
	dst[off+1] = byte(sg + dg*inv/255)
	dst[off+2] = byte(sr + dr*inv/255)
	dst[off+3] = byte(sa + da*inv/255)
}

func (o *LyricsOverlay) render() {
	o.mu.RLock()
	hwnd := o.hwnd
	st := o.style
	l1 := o.line1
	l2 := o.line2
	prog := o.progress
	w := int(o.width)
	h := int(o.height)
	o.mu.RUnlock()
	if hwnd == 0 || w <= 0 || h <= 0 {
		return
	}

	screenDC, _, _ := procGetDC.Call(0)
	if screenDC == 0 {
		return
	}
	defer procReleaseDC.Call(0, screenDC)

	outDC, _, _ := procCreateCompatibleDC.Call(screenDC)
	if outDC == 0 {
		return
	}
	defer procDeleteDC.Call(outDC)

	bmi := bitmapInfoHeader{
		biSize:        uint32(unsafe.Sizeof(bitmapInfoHeader{})),
		biWidth:       int32(w),
		biHeight:      -int32(h), // top-down 32-bit BGRA DIB
		biPlanes:      1,
		biBitCount:    32,
		biCompression: 0,
	}
	var outBits *byte
	outBmp, _, _ := procCreateDIBSection.Call(outDC, uintptr(unsafe.Pointer(&bmi)), 0, uintptr(unsafe.Pointer(&outBits)), 0, 0)
	if outBmp == 0 || outBits == nil {
		return
	}
	defer procDeleteObject.Call(outBmp)
	oldOutBmp, _, _ := procSelectObject.Call(outDC, outBmp)
	defer procSelectObject.Call(outDC, oldOutBmp)

	dst := unsafe.Slice(outBits, w*h*4)
	for i := range dst {
		dst[i] = 0
	}

	// Subtle dark glass pill background when unlocked so user can drag easily
	if !st.Locked {
		bg := rgbColor{r: 0x12, g: 0x12, b: 0x16}
		const radius = 12
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				if inRoundedRect(x, y, w, h, radius) {
					blendPremul(dst, (y*w+x)*4, bg, 0x60)
				}
			}
		}
	}

	alpha := byte(st.Opacity * 255)
	if alpha < 60 {
		alpha = 60
	}
	activeCol := parseHexRGB(st.ActiveColor, rgbColor{236, 65, 65})
	inactiveCol := parseHexRGB(st.InactiveColor, rgbColor{255, 255, 255})
	outlineCol := parseHexRGB(st.OutlineColor, rgbColor{20, 20, 24})

	renderGDITextLine(screenDC, dst, w, h, l1, st.FontFamily, st.FontSize, 12, st.FontSize+24, inactiveCol, activeCol, outlineCol, alpha, prog)
	if st.DualLine && strings.TrimSpace(l2) != "" {
		subSize := int(math.Round(float64(st.FontSize) * 0.68))
		if subSize < 14 {
			subSize = 14
		}
		renderGDITextLine(screenDC, dst, w, h, l2, st.FontFamily, subSize, st.FontSize+32, subSize+18, inactiveCol, inactiveCol, outlineCol, alpha, 0)
	}

	var wr rect
	_, _, _ = procGetWindowRect.Call(hwnd, uintptr(unsafe.Pointer(&wr)))
	dstPt := point{X: wr.Left, Y: wr.Top}
	sizePt := point{X: int32(w), Y: int32(h)}
	srcPt := point{X: 0, Y: 0}
	blend := blendFunction{
		BlendOp:             0, // AC_SRC_OVER
		SourceConstantAlpha: 255,
		AlphaFormat:         1, // AC_SRC_ALPHA
	}
	_, _, _ = procUpdateLayeredWindow.Call(
		hwnd,
		screenDC,
		uintptr(unsafe.Pointer(&dstPt)),
		uintptr(unsafe.Pointer(&sizePt)),
		outDC,
		uintptr(unsafe.Pointer(&srcPt)),
		0,
		uintptr(unsafe.Pointer(&blend)),
		2, // ULW_ALPHA
	)
}

func inRoundedRect(x, y, w, h, r int) bool {
	if x >= r && x < w-r {
		return true
	}
	if y >= r && y < h-r {
		return true
	}
	var cx, cy int
	if x < r {
		cx = r
	} else {
		cx = w - r - 1
	}
	if y < r {
		cy = r
	} else {
		cy = h - r - 1
	}
	dx, dy := x-cx, y-cy
	return dx*dx+dy*dy <= r*r
}

// renderGDITextLine renders anti-aliased white text onto a scratch black DIB using pure integer Win32 GDI,
// derives a smooth 2px circular outline mask, and composites stroke + base + karaoke active sweep onto dst.
func renderGDITextLine(
	screenDC uintptr,
	dst []byte,
	w, h int,
	text, fontFamily string,
	fontSize, topY, bandH int,
	baseCol, activeCol, outlineCol rgbColor,
	masterAlpha byte,
	progress float64,
) {
	text = strings.TrimSpace(text)
	if text == "" {
		return
	}
	maskDC, _, _ := procCreateCompatibleDC.Call(screenDC)
	if maskDC == 0 {
		return
	}
	defer procDeleteDC.Call(maskDC)

	bmi := bitmapInfoHeader{
		biSize:        uint32(unsafe.Sizeof(bitmapInfoHeader{})),
		biWidth:       int32(w),
		biHeight:      -int32(h),
		biPlanes:      1,
		biBitCount:    32,
		biCompression: 0,
	}
	var maskBits *byte
	maskBmp, _, _ := procCreateDIBSection.Call(maskDC, uintptr(unsafe.Pointer(&bmi)), 0, uintptr(unsafe.Pointer(&maskBits)), 0, 0)
	if maskBmp == 0 || maskBits == nil {
		return
	}
	defer procDeleteObject.Call(maskBmp)
	oldBmp, _, _ := procSelectObject.Call(maskDC, maskBmp)
	defer procSelectObject.Call(maskDC, oldBmp)

	// Negative height specifies exact character height in pixels
	hFont, _, _ := procCreateFontW.Call(
		uintptr(int32(-fontSize-6)),
		0, 0, 0,
		fwBold,
		0, 0, 0,
		defaultCharset,
		0, 0,
		antialiasedQuality,
		0,
		uintptr(unsafe.Pointer(utf16Ptr(fontFamily))),
	)
	if hFont == 0 {
		return
	}
	defer procDeleteObject.Call(hFont)
	oldFont, _, _ := procSelectObject.Call(maskDC, hFont)
	defer procSelectObject.Call(maskDC, oldFont)

	_, _, _ = procSetBkMode.Call(maskDC, bkTransparent)
	_, _, _ = procSetTextColor.Call(maskDC, 0x00FFFFFF)

	u16 := windows.StringToUTF16(text)
	charLen := len(u16) - 1
	if charLen <= 0 {
		return
	}

	var ext sizeStruct
	_, _, _ = procGetTextExtentPoint32W.Call(maskDC, uintptr(unsafe.Pointer(&u16[0])), uintptr(charLen), uintptr(unsafe.Pointer(&ext)))

	rc := rect{Left: 16, Top: int32(topY), Right: int32(w - 16), Bottom: int32(topY + bandH)}
	_, _, _ = procDrawTextW.Call(
		maskDC,
		uintptr(unsafe.Pointer(&u16[0])),
		uintptr(charLen),
		uintptr(unsafe.Pointer(&rc)),
		dtCenter|dtVCenter|dtSingleLine|dtNoPrefix|dtEndEllipsis,
	)

	src := unsafe.Slice(maskBits, w*h*4)
	yMin := topY - 4
	if yMin < 0 {
		yMin = 0
	}
	yMax := topY + bandH + 4
	if yMax > h {
		yMax = h
	}

	// Compute actual centered text horizontal span for accurate karaoke sweep
	textW := int(ext.cx)
	maxW := w - 32
	if textW <= 0 || textW > maxW {
		textW = maxW
	}
	textLeft := (w - textW) / 2
	sweepX := textLeft + int(math.Round(float64(textW)*progress))

	// Circular 2px dilation offsets for smooth outline
	type offset struct{ dx, dy int }
	kernel := [...]offset{
		{-2, -1}, {-2, 0}, {-2, 1},
		{-1, -2}, {-1, -1}, {-1, 0}, {-1, 1}, {-1, 2},
		{0, -2}, {0, -1}, {0, 1}, {0, 2},
		{1, -2}, {1, -1}, {1, 0}, {1, 1}, {1, 2},
		{2, -1}, {2, 0}, {2, 1},
	}

	for y := yMin; y < yMax; y++ {
		for x := 12; x < w-12; x++ {
			off := (y*w + x) * 4
			// White text on black background -> green channel is exact anti-aliased glyph coverage
			cov := src[off+1]

			var outCov byte
			for _, k := range kernel {
				nx, ny := x+k.dx, y+k.dy
				if nx >= 0 && nx < w && ny >= 0 && ny < h {
					v := src[(ny*w+nx)*4+1]
					if v > outCov {
						outCov = v
					}
				}
			}
			if outCov > 0 {
				oa := byte(uint32(outCov) * uint32(masterAlpha) / 255)
				blendPremul(dst, off, outlineCol, oa)
			}
			if cov > 0 {
				ta := byte(uint32(cov) * uint32(masterAlpha) / 255)
				col := baseCol
				if progress > 0.005 && x < sweepX {
					col = activeCol
				}
				blendPremul(dst, off, col, ta)
			}
		}
	}
}
