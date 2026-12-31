//go:build ignore

// Pure-Go generator for Windows .ico and COFF .syso resource files (386, amd64, arm64)
// from the Android app's lib/assets/logo.png.
// Zero external dependencies; embeds RT_ICON, RT_GROUP_ICON (ID=1), and RT_MANIFEST (ID=1).
package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"math"
	"os"
	"path/filepath"
	"sort"
)

const appManifest = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity version="2.3.0.0" processorArchitecture="*" name="ECells.Music.Windows" type="win32"/>
  <description>易格音乐 - 轻巧好听的桌面音乐播放器</description>
  <dependency>
    <dependentAssembly>
      <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
    </dependentAssembly>
  </dependency>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{35138b9a-5d96-4fbd-8e2d-a2440225f93a}"/>
      <supportedOS Id="{4a2f28e3-53b9-4441-ba9c-d69d4a4a6e38}"/>
      <supportedOS Id="{1f676c76-80e1-4239-95bb-83d0f6d0da78}"/>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
    </application>
  </compatibility>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security>
      <requestedPrivileges>
        <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
      </requestedPrivileges>
    </security>
  </trustInfo>
</assembly>
`

type iconFrame struct {
	size int
	data []byte
}

func main() {
	if len(os.Args) < 4 {
		fmt.Fprintf(os.Stderr, "usage: go run gen_win_icon.go <logo.png> <out.ico> <cmd_dir>\n")
		os.Exit(1)
	}
	logoPath := os.Args[1]
	icoPath := os.Args[2]
	cmdDir := os.Args[3]

	var srcImg image.Image
	if logoPath == "builtin" {
		rendered := renderClassicFlatIcon(1024)
		srcImg = rendered
		pngOut := filepath.Join(filepath.Dir(icoPath), "app_icon.png")
		if err := os.MkdirAll(filepath.Dir(pngOut), 0755); err == nil {
			if pf, perr := os.Create(pngOut); perr == nil {
				_ = png.Encode(pf, rendered)
				_ = pf.Close()
				fmt.Printf("[OK] generated %s (1024x1024 flat rounded icon)\n", pngOut)
			}
		}
	} else {
		f, err := os.Open(logoPath)
		if err != nil {
			fatalf("open logo: %v", err)
		}
		defer f.Close()

		var decErr error
		srcImg, decErr = png.Decode(f)
		if decErr != nil {
			fatalf("decode png: %v", decErr)
		}
	}

	// Standard multi-resolution Windows icon sizes:
	// 16, 32, 48, 64 as 32-bit BGRA DIB (100% Win7 LoadIconW/Explorer safe)
	// 256 as PNG-compressed Vista/Win7+ high-DPI icon
	sizes := []int{16, 32, 48, 64, 256}
	frames := make([]iconFrame, 0, len(sizes))
	for _, sz := range sizes {
		resized := resizeBilinear(srcImg, sz, sz)
		if sz == 256 {
			var buf bytes.Buffer
			if err := png.Encode(&buf, resized); err != nil {
				fatalf("encode 256 png: %v", err)
			}
			frames = append(frames, iconFrame{size: sz, data: buf.Bytes()})
		} else {
			frames = append(frames, iconFrame{size: sz, data: encodeIconDIB(resized)})
		}
	}

	if err := os.MkdirAll(filepath.Dir(icoPath), 0755); err != nil {
		fatalf("mkdir ico dir: %v", err)
	}
	if err := os.WriteFile(icoPath, buildICO(frames), 0644); err != nil {
		fatalf("write ico: %v", err)
	}
	fmt.Printf("[OK] generated %s (%d sizes)\n", icoPath, len(frames))

	groupIcon := buildGroupIconDir(frames)
	rsrcEntries := make([]rsrcLeaf, 0, len(frames)+2)
	for i, fr := range frames {
		rsrcEntries = append(rsrcEntries, rsrcLeaf{
			typ:  3, // RT_ICON
			id:   uint32(i + 1),
			lang: 0x0409,
			data: fr.data,
		})
	}
	rsrcEntries = append(rsrcEntries, rsrcLeaf{
		typ:  14, // RT_GROUP_ICON
		id:   1,
		lang: 0x0409,
		data: groupIcon,
	})
	rsrcEntries = append(rsrcEntries, rsrcLeaf{
		typ:  24, // RT_MANIFEST
		id:   1,
		lang: 0x0409,
		data: []byte(appManifest),
	})

	targets := []struct {
		goarch  string
		machine uint16
		relType uint16
		charac  uint16
	}{
		{"386", 0x014c, 0x0007, 0x0100},   // IMAGE_FILE_MACHINE_I386, IMAGE_REL_I386_DIR32NB
		{"amd64", 0x8664, 0x0003, 0x0020}, // IMAGE_FILE_MACHINE_AMD64, IMAGE_REL_AMD64_ADDR32NB
		{"arm64", 0xaa64, 0x0002, 0x0020}, // IMAGE_FILE_MACHINE_ARM64, IMAGE_REL_ARM64_ADDR32NB
	}
	for _, t := range targets {
		coff := buildRsrcCOFF(rsrcEntries, t.machine, t.relType, t.charac)
		out := filepath.Join(cmdDir, fmt.Sprintf("rsrc_windows_%s.syso", t.goarch))
		if err := os.WriteFile(out, coff, 0644); err != nil {
			fatalf("write %s: %v", out, err)
		}
		fmt.Printf("[OK] generated %s (%d bytes)\n", out, len(coff))
	}
}

func fatalf(format string, args ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
	os.Exit(1)
}

// renderClassicFlatIcon renders Option B: a crisp, flat (no gradient) classic Chinese red
// rounded-square music icon with an open vinyl ring and bold centered eighth-note glyph.
func renderClassicFlatIcon(size int) *image.NRGBA {
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	bgColor := color.NRGBA{R: 0xE6, G: 0x2E, B: 0x2E, A: 0xFF} // Pure flat classic Chinese red
	fgColor := color.NRGBA{R: 0xFF, G: 0xFF, B: 0xFF, A: 0xFF}

	const aa = 4 // 4x4 supersampling for silky-smooth vector edges
	invAA := 1.0 / float64(aa)
	invSize := 1.0 / float64(size)

	// Rounded square SDF in [0, 1]
	sdfRoundRect := func(x, y, cx, cy, hx, hy, r float64) float64 {
		qx := math.Abs(x-cx) - (hx - r)
		qy := math.Abs(y-cy) - (hy - r)
		mx := math.Max(qx, 0)
		my := math.Max(qy, 0)
		return math.Hypot(mx, my) + math.Min(math.Max(qx, qy), 0) - r
	}

	// Capsule (rounded line segment) SDF
	sdfCapsule := func(x, y, ax, ay, bx, by, r float64) float64 {
		pax, pay := x-ax, y-ay
		bax, bay := bx-ax, by-ay
		h := (pax*bax + pay*bay) / (bax*bax + bay*bay)
		if h < 0 {
			h = 0
		} else if h > 1 {
			h = 1
		}
		return math.Hypot(pax-bax*h, pay-bay*h) - r
	}

	// Rotated ellipse (tilted bottom-left to top-right)
	ang := 22.0 * math.Pi / 180.0
	cosA, sinA := math.Cos(ang), math.Sin(ang)
	inRotatedEllipse := func(x, y, cx, cy, rx, ry float64) bool {
		dx, dy := x-cx, y-cy
		lx := dx*cosA - dy*sinA
		ly := dx*sinA + dy*cosA
		return (lx*lx)/(rx*rx)+(ly*ly)/(ry*ry) <= 1.0
	}

	// Precompute round cap centers for the open vinyl ring
	cap1Rad := -58.0 * math.Pi / 180.0
	cap2Rad := -18.0 * math.Pi / 180.0
	cap1X, cap1Y := 0.5+0.320*math.Cos(cap1Rad), 0.5+0.320*math.Sin(cap1Rad)
	cap2X, cap2Y := 0.5+0.320*math.Cos(cap2Rad), 0.5+0.320*math.Sin(cap2Rad)

	inNoteGlyph := func(x, y float64) bool {
		dx, dy := x-0.5, y-0.5
		dist := math.Hypot(dx, dy)
		// Outer vinyl ring with elegant diagonal opening at top-right
		if dist >= 0.285 && dist <= 0.355 {
			angle := math.Atan2(dy, dx) * 180.0 / math.Pi
			if !(angle > -58 && angle < -18) {
				return true
			}
		}
		// Smooth round caps on the ring opening
		if math.Hypot(x-cap1X, y-cap1Y) <= 0.035 || math.Hypot(x-cap2X, y-cap2Y) <= 0.035 {
			return true
		}
		// Centered bold eighth-note inside the vinyl ring
		if inRotatedEllipse(x, y, 0.445, 0.625, 0.095, 0.074) {
			return true
		}
		if sdfCapsule(x, y, 0.506, 0.605, 0.506, 0.295, 0.034) <= 0 {
			return true
		}
		if sdfCapsule(x, y, 0.506, 0.295, 0.635, 0.360, 0.034) <= 0 {
			return true
		}
		return false
	}

	for py := 0; py < size; py++ {
		for px := 0; px < size; px++ {
			bgHits := 0
			fgHits := 0
			for sy := 0; sy < aa; sy++ {
				y := (float64(py) + (float64(sy)+0.5)*invAA) * invSize
				for sx := 0; sx < aa; sx++ {
					x := (float64(px) + (float64(sx)+0.5)*invAA) * invSize
					if sdfRoundRect(x, y, 0.5, 0.5, 0.47, 0.47, 0.215) <= 0 {
						bgHits++
						if inNoteGlyph(x, y) {
							fgHits++
						}
					}
				}
			}
			if bgHits == 0 {
				continue
			}
			total := float64(aa * aa)
			alpha := float64(bgHits) / total
			fgRatio := float64(fgHits) / float64(bgHits)
			r := float64(bgColor.R)*(1-fgRatio) + float64(fgColor.R)*fgRatio
			g := float64(bgColor.G)*(1-fgRatio) + float64(fgColor.G)*fgRatio
			b := float64(bgColor.B)*(1-fgRatio) + float64(fgColor.B)*fgRatio

			off := py*img.Stride + px*4
			img.Pix[off+0] = uint8(r + 0.5)
			img.Pix[off+1] = uint8(g + 0.5)
			img.Pix[off+2] = uint8(b + 0.5)
			img.Pix[off+3] = uint8(alpha*255 + 0.5)
		}
	}
	return img
}

// resizeBilinear scales src to (dstW, dstH) using box-averaged bilinear sampling for crisp downscaling.
func resizeBilinear(src image.Image, dstW, dstH int) *image.NRGBA {
	b := src.Bounds()
	srcW := b.Dx()
	srcH := b.Dy()
	nrgba := image.NewNRGBA(image.Rect(0, 0, srcW, srcH))
	draw.Draw(nrgba, nrgba.Bounds(), src, b.Min, draw.Src)

	dst := image.NewNRGBA(image.Rect(0, 0, dstW, dstH))
	scaleX := float64(srcW) / float64(dstW)
	scaleY := float64(srcH) / float64(dstH)

	for y := 0; y < dstH; y++ {
		y0 := int(float64(y) * scaleY)
		y1 := int(float64(y+1) * scaleY)
		if y1 <= y0 {
			y1 = y0 + 1
		}
		if y1 > srcH {
			y1 = srcH
		}
		for x := 0; x < dstW; x++ {
			x0 := int(float64(x) * scaleX)
			x1 := int(float64(x+1) * scaleX)
			if x1 <= x0 {
				x1 = x0 + 1
			}
			if x1 > srcW {
				x1 = srcW
			}
			var sr, sg, sb, sa, cnt float64
			for sy := y0; sy < y1; sy++ {
				for sx := x0; sx < x1; sx++ {
					off := sy*nrgba.Stride + sx*4
					a := float64(nrgba.Pix[off+3])
					sr += float64(nrgba.Pix[off+0]) * a
					sg += float64(nrgba.Pix[off+1]) * a
					sb += float64(nrgba.Pix[off+2]) * a
					sa += a
					cnt++
				}
			}
			doff := y*dst.Stride + x*4
			if sa > 0 {
				dst.Pix[doff+0] = uint8(sr/sa + 0.5)
				dst.Pix[doff+1] = uint8(sg/sa + 0.5)
				dst.Pix[doff+2] = uint8(sb/sa + 0.5)
				dst.Pix[doff+3] = uint8(sa/cnt + 0.5)
			}
		}
	}
	return dst
}

// encodeIconDIB encodes an NRGBA image as a 32-bit BGRA BITMAPINFOHEADER + XOR bitmap + AND mask.
func encodeIconDIB(img *image.NRGBA) []byte {
	w := img.Bounds().Dx()
	h := img.Bounds().Dy()
	andRowBytes := ((w + 31) / 32) * 4
	xorSize := w * h * 4
	andSize := andRowBytes * h

	var buf bytes.Buffer
	// BITMAPINFOHEADER (40 bytes)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(40))
	_ = binary.Write(&buf, binary.LittleEndian, int32(w))
	_ = binary.Write(&buf, binary.LittleEndian, int32(h*2)) // height includes AND mask
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))  // planes
	_ = binary.Write(&buf, binary.LittleEndian, uint16(32)) // bpp
	_ = binary.Write(&buf, binary.LittleEndian, uint32(0))  // BI_RGB
	_ = binary.Write(&buf, binary.LittleEndian, uint32(xorSize+andSize))
	_ = binary.Write(&buf, binary.LittleEndian, int32(0))
	_ = binary.Write(&buf, binary.LittleEndian, int32(0))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(0))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(0))

	// Bottom-up BGRA pixels
	for y := h - 1; y >= 0; y-- {
		for x := 0; x < w; x++ {
			off := y*img.Stride + x*4
			buf.WriteByte(img.Pix[off+2]) // B
			buf.WriteByte(img.Pix[off+1]) // G
			buf.WriteByte(img.Pix[off+0]) // R
			buf.WriteByte(img.Pix[off+3]) // A
		}
	}

	// Bottom-up 1-bit AND mask (1 = transparent, 0 = opaque)
	row := make([]byte, andRowBytes)
	for y := h - 1; y >= 0; y-- {
		for i := range row {
			row[i] = 0
		}
		for x := 0; x < w; x++ {
			off := y*img.Stride + x*4
			if img.Pix[off+3] < 128 {
				row[x/8] |= 1 << uint(7-(x%8))
			}
		}
		buf.Write(row)
	}
	return buf.Bytes()
}

func buildICO(frames []iconFrame) []byte {
	var buf bytes.Buffer
	// ICONDIR
	_ = binary.Write(&buf, binary.LittleEndian, uint16(0))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(len(frames)))

	offset := uint32(6 + 16*len(frames))
	for _, fr := range frames {
		dim := byte(fr.size)
		if fr.size >= 256 {
			dim = 0
		}
		buf.WriteByte(dim)
		buf.WriteByte(dim)
		buf.WriteByte(0)
		buf.WriteByte(0)
		_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
		_ = binary.Write(&buf, binary.LittleEndian, uint16(32))
		_ = binary.Write(&buf, binary.LittleEndian, uint32(len(fr.data)))
		_ = binary.Write(&buf, binary.LittleEndian, offset)
		offset += uint32(len(fr.data))
	}
	for _, fr := range frames {
		buf.Write(fr.data)
	}
	return buf.Bytes()
}

func buildGroupIconDir(frames []iconFrame) []byte {
	var buf bytes.Buffer
	_ = binary.Write(&buf, binary.LittleEndian, uint16(0))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(len(frames)))
	for i, fr := range frames {
		dim := byte(fr.size)
		if fr.size >= 256 {
			dim = 0
		}
		buf.WriteByte(dim)
		buf.WriteByte(dim)
		buf.WriteByte(0)
		buf.WriteByte(0)
		_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
		_ = binary.Write(&buf, binary.LittleEndian, uint16(32))
		_ = binary.Write(&buf, binary.LittleEndian, uint32(len(fr.data)))
		_ = binary.Write(&buf, binary.LittleEndian, uint16(i+1)) // RT_ICON ID
	}
	return buf.Bytes()
}

type rsrcLeaf struct {
	typ  uint32
	id   uint32
	lang uint32
	data []byte
}

func buildRsrcCOFF(leaves []rsrcLeaf, machine, relType, charac uint16) []byte {
	// Group by Type -> ID -> Lang (all sorted ascending as required by PE spec)
	typeMap := map[uint32]map[uint32][]rsrcLeaf{}
	for _, lf := range leaves {
		if typeMap[lf.typ] == nil {
			typeMap[lf.typ] = map[uint32][]rsrcLeaf{}
		}
		typeMap[lf.typ][lf.id] = append(typeMap[lf.typ][lf.id], lf)
	}

	types := make([]uint32, 0, len(typeMap))
	for t := range typeMap {
		types = append(types, t)
	}
	sort.Slice(types, func(i, j int) bool { return types[i] < types[j] })

	// Compute layout sizes for the 3-level resource directory tree
	// Level 1: 1 root directory
	dirSize := func(n int) uint32 { return uint32(16 + 8*n) }
	off := dirSize(len(types))

	typeDirOff := map[uint32]uint32{}
	idListByType := map[uint32][]uint32{}
	for _, t := range types {
		ids := make([]uint32, 0, len(typeMap[t]))
		for id := range typeMap[t] {
			ids = append(ids, id)
		}
		sort.Slice(ids, func(i, j int) bool { return ids[i] < ids[j] })
		idListByType[t] = ids
		typeDirOff[t] = off
		off += dirSize(len(ids))
	}

	type langKey struct{ t, id uint32 }
	langDirOff := map[langKey]uint32{}
	for _, t := range types {
		for _, id := range idListByType[t] {
			lvs := typeMap[t][id]
			sort.Slice(lvs, func(i, j int) bool { return lvs[i].lang < lvs[j].lang })
			typeMap[t][id] = lvs
			langDirOff[langKey{t, id}] = off
			off += dirSize(len(lvs))
		}
	}

	// Data entries (16 bytes each)
	type dataKey struct{ t, id, lang uint32 }
	dataEntryOff := map[dataKey]uint32{}
	orderedLeaves := make([]rsrcLeaf, 0, len(leaves))
	for _, t := range types {
		for _, id := range idListByType[t] {
			for _, lf := range typeMap[t][id] {
				dataEntryOff[dataKey{t, id, lf.lang}] = off
				off += 16
				orderedLeaves = append(orderedLeaves, lf)
			}
		}
	}

	// Align payload start to 4 bytes
	align4 := func(v uint32) uint32 { return (v + 3) &^ 3 }
	off = align4(off)
	payloadOff := map[dataKey]uint32{}
	for _, lf := range orderedLeaves {
		payloadOff[dataKey{lf.typ, lf.id, lf.lang}] = off
		off = align4(off + uint32(len(lf.data)))
	}

	// Serialize .rsrc section
	rsrc := make([]byte, off)
	writeDirHeader := func(pos uint32, idCount uint16) {
		binary.LittleEndian.PutUint16(rsrc[pos+14:], idCount)
	}
	writeDirEntry := func(pos uint32, nameOrID, subOff uint32, isSubDir bool) {
		binary.LittleEndian.PutUint32(rsrc[pos:], nameOrID)
		v := subOff
		if isSubDir {
			v |= 0x80000000
		}
		binary.LittleEndian.PutUint32(rsrc[pos+4:], v)
	}

	// Root dir
	writeDirHeader(0, uint16(len(types)))
	for i, t := range types {
		writeDirEntry(uint32(16+i*8), t, typeDirOff[t], true)
	}
	// Type dirs
	for _, t := range types {
		base := typeDirOff[t]
		ids := idListByType[t]
		writeDirHeader(base, uint16(len(ids)))
		for i, id := range ids {
			writeDirEntry(base+uint32(16+i*8), id, langDirOff[langKey{t, id}], true)
		}
	}
	// Lang dirs
	for _, t := range types {
		for _, id := range idListByType[t] {
			base := langDirOff[langKey{t, id}]
			lvs := typeMap[t][id]
			writeDirHeader(base, uint16(len(lvs)))
			for i, lf := range lvs {
				writeDirEntry(base+uint32(16+i*8), lf.lang, dataEntryOff[dataKey{t, id, lf.lang}], false)
			}
		}
	}
	// Data entries + relocations + payloads
	relocOffsets := make([]uint32, 0, len(orderedLeaves))
	for _, lf := range orderedLeaves {
		k := dataKey{lf.typ, lf.id, lf.lang}
		dePos := dataEntryOff[k]
		pPos := payloadOff[k]
		binary.LittleEndian.PutUint32(rsrc[dePos+0:], pPos)
		binary.LittleEndian.PutUint32(rsrc[dePos+4:], uint32(len(lf.data)))
		relocOffsets = append(relocOffsets, dePos)
		copy(rsrc[pPos:], lf.data)
	}

	// Assemble COFF object file
	const (
		coffHdrSize = 20
		secHdrSize  = 40
		relocSize   = 10
	)
	rawDataPtr := uint32(coffHdrSize + secHdrSize)
	relocPtr := rawDataPtr + uint32(len(rsrc))
	symTabPtr := relocPtr + uint32(len(relocOffsets)*relocSize)

	var out bytes.Buffer
	// COFF File Header (20 bytes)
	_ = binary.Write(&out, binary.LittleEndian, machine)
	_ = binary.Write(&out, binary.LittleEndian, uint16(1)) // NumberOfSections
	_ = binary.Write(&out, binary.LittleEndian, uint32(0)) // TimeDateStamp
	_ = binary.Write(&out, binary.LittleEndian, symTabPtr)
	_ = binary.Write(&out, binary.LittleEndian, uint32(1)) // NumberOfSymbols
	_ = binary.Write(&out, binary.LittleEndian, uint16(0)) // SizeOfOptionalHeader
	_ = binary.Write(&out, binary.LittleEndian, charac)

	// Section Header: .rsrc (40 bytes)
	secName := [8]byte{'.', 'r', 's', 'r', 'c', 0, 0, 0}
	out.Write(secName[:])
	_ = binary.Write(&out, binary.LittleEndian, uint32(0))                // VirtualSize
	_ = binary.Write(&out, binary.LittleEndian, uint32(0))                // VirtualAddress
	_ = binary.Write(&out, binary.LittleEndian, uint32(len(rsrc)))        // SizeOfRawData
	_ = binary.Write(&out, binary.LittleEndian, rawDataPtr)               // PointerToRawData
	_ = binary.Write(&out, binary.LittleEndian, relocPtr)                 // PointerToRelocations
	_ = binary.Write(&out, binary.LittleEndian, uint32(0))                // PointerToLinenumbers
	_ = binary.Write(&out, binary.LittleEndian, uint16(len(relocOffsets)))// NumberOfRelocations
	_ = binary.Write(&out, binary.LittleEndian, uint16(0))                // NumberOfLinenumbers
	_ = binary.Write(&out, binary.LittleEndian, uint32(0x40000040))       // IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_MEM_READ

	// Section Raw Data
	out.Write(rsrc)

	// Relocations
	for _, rOff := range relocOffsets {
		_ = binary.Write(&out, binary.LittleEndian, rOff)
		_ = binary.Write(&out, binary.LittleEndian, uint32(0)) // SymbolTableIndex (.rsrc)
		_ = binary.Write(&out, binary.LittleEndian, relType)
	}

	// Symbol Table (1 symbol = 18 bytes)
	out.Write(secName[:])
	_ = binary.Write(&out, binary.LittleEndian, uint32(0)) // Value
	_ = binary.Write(&out, binary.LittleEndian, int16(1))  // SectionNumber (1-based)
	_ = binary.Write(&out, binary.LittleEndian, uint16(0)) // Type
	out.WriteByte(3)                                       // IMAGE_SYM_CLASS_STATIC
	out.WriteByte(0)                                       // NumberOfAuxSymbols

	// String Table (4 bytes size = empty)
	_ = binary.Write(&out, binary.LittleEndian, uint32(4))

	return out.Bytes()
}
