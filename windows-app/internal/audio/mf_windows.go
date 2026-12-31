//go:build windows

package audio

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"runtime"
	"sync"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Pure-Go Windows Media Foundation COM decoder (mfplat.dll + mfreadwrite.dll)
// Supports Win7 SP1+ AAC/M4A/WMA/MP3 with zero external binary bloat.

var (
	mfOnce     sync.Once
	mfInitErr  error
	modMFPlat  = windows.NewLazySystemDLL("mfplat.dll")
	modMFRead  = windows.NewLazySystemDLL("mfreadwrite.dll")
	modOle32   = windows.NewLazySystemDLL("ole32.dll")

	procMFStartup              = modMFPlat.NewProc("MFStartup")
	procMFCreateMediaType      = modMFPlat.NewProc("MFCreateMediaType")
	procMFCreateSourceReader   = modMFRead.NewProc("MFCreateSourceReaderFromURL")
	procCoInitializeEx         = modOle32.NewProc("CoInitializeEx")
	procCoUninitialize         = modOle32.NewProc("CoUninitialize")
	procPropVariantClear       = modOle32.NewProc("PropVariantClear")
)

const (
	mfVersionWin7                    = 0x00020070
	mfSourceReaderFirstAudioStream   = 0xFFFFFFFD
	mfSourceReaderFlagEndOfStream    = 0x00000002
	mfMediaTypeAudioStr              = "{73647561-0000-0010-8000-00AA00389B71}"
	mfAudioFormatPCMStr              = "{00000001-0000-0010-8000-00AA00389B71}"
)

var (
	mfMTMajorType           = windows.GUID{Data1: 0x48eba18e, Data2: 0xf8c9, Data3: 0x4687, Data4: [8]byte{0xbf, 0x11, 0x0a, 0x74, 0xc9, 0xf9, 0x6a, 0x8f}}
	mfMTSubtype             = windows.GUID{Data1: 0xf7e34c9a, Data2: 0x42e8, Data3: 0x4714, Data4: [8]byte{0xb7, 0x4b, 0xcb, 0x29, 0xd7, 0x2c, 0x35, 0xe5}}
	mfMTAudioNumChannels    = windows.GUID{Data1: 0x37e48bf5, Data2: 0x645e, Data3: 0x4c5b, Data4: [8]byte{0x89, 0xde, 0xad, 0xa9, 0xe2, 0x9b, 0x69, 0x6a}}
	mfMTAudioSamplesPerSec  = windows.GUID{Data1: 0x5faeeae7, Data2: 0x0290, Data3: 0x4c31, Data4: [8]byte{0x9e, 0x8a, 0xc5, 0x34, 0xf6, 0x8d, 0x9d, 0xba}}
	mfMTAudioBitsPerSample  = windows.GUID{Data1: 0xf2deb57f, Data2: 0x40fa, Data3: 0x4764, Data4: [8]byte{0xaa, 0x33, 0xed, 0x4f, 0x2d, 0x1f, 0xf6, 0x69}}
	mfMediaTypeAudio        = windows.GUID{Data1: 0x73647561, Data2: 0x0000, Data3: 0x0010, Data4: [8]byte{0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}}
	mfAudioFormatPCM        = windows.GUID{Data1: 0x00000001, Data2: 0x0000, Data3: 0x0010, Data4: [8]byte{0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}}
	mfPDDuration            = windows.GUID{Data1: 0x6c990d33, Data2: 0xbb8e, Data3: 0x477a, Data4: [8]byte{0x85, 0x98, 0xd5, 0x5d, 0x96, 0xf8, 0xe0, 0x25}}
)

type comVtbl struct {
	methods [64]uintptr
}

type comObj struct {
	vtbl *comVtbl
}

func comRelease(obj *comObj) {
	if obj != nil {
		_, _, _ = syscall.SyscallN(obj.vtbl.methods[2], uintptr(unsafe.Pointer(obj)))
	}
}

type propVariant struct {
	vt  uint16
	r1  uint16
	r2  uint16
	r3  uint16
	val int64
	_   int64
}

func initMF() error {
	mfOnce.Do(func() {
		_, _, _ = procCoInitializeEx.Call(0, 0) // COINIT_MULTITHREADED
		hr, _, _ := procMFStartup.Call(mfVersionWin7, 0)
		if int32(hr) < 0 {
			// Fallback to Win7 MF_VERSION 0x00010070
			hr, _, _ = procMFStartup.Call(0x00010070, 0)
			if int32(hr) < 0 {
				mfInitErr = errors.New("Media Foundation unavailable")
			}
		}
	})
	return mfInitErr
}

type mfStream struct {
	reader       *comObj
	sampleRate   int
	channels     int
	durationMs   int64
	posFrames    int64
	pending      []float32
	comInited    bool
	threadLocked bool
}

func openMediaFoundationStream(path string) (PCMStream, error) {
	if err := initMF(); err != nil {
		return nil, err
	}
	u16, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}

	runtime.LockOSThread()
	hrCom, _, _ := procCoInitializeEx.Call(0, 0) // COINIT_MULTITHREADED
	comInited := hrCom == 0 || hrCom == 1       // S_OK or S_FALSE
	cleanupThread := func() {
		if comInited {
			_, _, _ = procCoUninitialize.Call()
		}
		runtime.UnlockOSThread()
	}

	var reader *comObj
	hr, _, _ := procMFCreateSourceReader.Call(
		uintptr(unsafe.Pointer(u16)),
		0,
		uintptr(unsafe.Pointer(&reader)),
	)
	if int32(hr) < 0 || reader == nil {
		cleanupThread()
		return nil, errors.New("MFCreateSourceReaderFromURL failed")
	}

	// Select only first audio stream: IMFSourceReader::SetStreamSelection (vtable index 4)
	_, _, _ = syscall.SyscallN(reader.vtbl.methods[4], uintptr(unsafe.Pointer(reader)), 0xFFFFFFFE, 0) // ALL_STREAMS = FALSE
	_, _, _ = syscall.SyscallN(reader.vtbl.methods[4], uintptr(unsafe.Pointer(reader)), mfSourceReaderFirstAudioStream, 1)

	// Request PCM 16-bit stereo output
	var partialType *comObj
	hr, _, _ = procMFCreateMediaType.Call(uintptr(unsafe.Pointer(&partialType)))
	if int32(hr) < 0 || partialType == nil {
		comRelease(reader)
		cleanupThread()
		return nil, errors.New("MFCreateMediaType failed")
	}
	// IMFAttributes::SetGUID (vtable index 24), SetUINT32 (vtable index 21)
	_, _, _ = syscall.SyscallN(partialType.vtbl.methods[24], uintptr(unsafe.Pointer(partialType)), uintptr(unsafe.Pointer(&mfMTMajorType)), uintptr(unsafe.Pointer(&mfMediaTypeAudio)))
	_, _, _ = syscall.SyscallN(partialType.vtbl.methods[24], uintptr(unsafe.Pointer(partialType)), uintptr(unsafe.Pointer(&mfMTSubtype)), uintptr(unsafe.Pointer(&mfAudioFormatPCM)))
	_, _, _ = syscall.SyscallN(partialType.vtbl.methods[21], uintptr(unsafe.Pointer(partialType)), uintptr(unsafe.Pointer(&mfMTAudioNumChannels)), 2)
	_, _, _ = syscall.SyscallN(partialType.vtbl.methods[21], uintptr(unsafe.Pointer(partialType)), uintptr(unsafe.Pointer(&mfMTAudioBitsPerSample)), 16)

	// IMFSourceReader::SetCurrentMediaType (vtable index 7)
	hr, _, _ = syscall.SyscallN(reader.vtbl.methods[7], uintptr(unsafe.Pointer(reader)), mfSourceReaderFirstAudioStream, 0, uintptr(unsafe.Pointer(partialType)))
	comRelease(partialType)
	if int32(hr) < 0 {
		comRelease(reader)
		cleanupThread()
		return nil, errors.New("MF SetCurrentMediaType PCM failed")
	}

	// Read back actual sample rate via GetCurrentMediaType (vtable index 6)
	sr := 44100
	var actualType *comObj
	hr, _, _ = syscall.SyscallN(reader.vtbl.methods[6], uintptr(unsafe.Pointer(reader)), mfSourceReaderFirstAudioStream, uintptr(unsafe.Pointer(&actualType)))
	if int32(hr) >= 0 && actualType != nil {
		var val uint32
		// IMFAttributes::GetUINT32 (vtable index 7)
		hr2, _, _ := syscall.SyscallN(actualType.vtbl.methods[7], uintptr(unsafe.Pointer(actualType)), uintptr(unsafe.Pointer(&mfMTAudioSamplesPerSec)), uintptr(unsafe.Pointer(&val)))
		if int32(hr2) >= 0 && val > 0 {
			sr = int(val)
		}
		comRelease(actualType)
	}

	// Query duration via IMFSourceReader::GetPresentationAttribute (vtable index 12)
	var durMs int64
	var pv propVariant
	hr, _, _ = syscall.SyscallN(reader.vtbl.methods[12], uintptr(unsafe.Pointer(reader)), 0xFFFFFFFF, uintptr(unsafe.Pointer(&mfPDDuration)), uintptr(unsafe.Pointer(&pv)))
	if int32(hr) >= 0 {
		if (pv.vt == 20 || pv.vt == 21) && pv.val > 0 { // VT_I8 or VT_UI8
			durMs = pv.val / 10000 // 100ns units -> ms
		}
		if pv.vt != 0 {
			_, _, _ = procPropVariantClear.Call(uintptr(unsafe.Pointer(&pv)))
		}
	}

	return &mfStream{
		reader:       reader,
		sampleRate:   sr,
		channels:     2,
		durationMs:   durMs,
		comInited:    comInited,
		threadLocked: true,
	}, nil
}

func (s *mfStream) SampleRate() int   { return s.sampleRate }
func (s *mfStream) DurationMs() int64 { return s.durationMs }
func (s *mfStream) PositionMs() int64 {
	if s.sampleRate <= 0 {
		return 0
	}
	return s.posFrames * 1000 / int64(s.sampleRate)
}

func (s *mfStream) ReadStereo(dst []float32) (int, error) {
	written := 0
	for written+1 < len(dst) {
		if len(s.pending) > 0 {
			n := len(dst) - written
			if n > len(s.pending) {
				n = len(s.pending)
			}
			n = n - (n % 2)
			copy(dst[written:written+n], s.pending[:n])
			s.pending = s.pending[n:]
			written += n
			s.posFrames += int64(n / 2)
			continue
		}

		var streamIdx, flags uint32
		var timestamp int64
		var sample *comObj
		// IMFSourceReader::ReadSample (vtable index 9)
		hr, _, _ := syscall.SyscallN(
			s.reader.vtbl.methods[9],
			uintptr(unsafe.Pointer(s.reader)),
			mfSourceReaderFirstAudioStream,
			0,
			uintptr(unsafe.Pointer(&streamIdx)),
			uintptr(unsafe.Pointer(&flags)),
			uintptr(unsafe.Pointer(&timestamp)),
			uintptr(unsafe.Pointer(&sample)),
		)
		if int32(hr) < 0 {
			if written > 0 {
				return written, nil
			}
			return 0, fmt.Errorf("MF ReadSample failed: 0x%x", uint32(hr))
		}
		if flags&mfSourceReaderFlagEndOfStream != 0 {
			comRelease(sample)
			if written > 0 {
				return written, nil
			}
			return 0, io.EOF
		}
		if sample == nil {
			continue
		}

		// IMFSample::ConvertToContiguousBuffer (vtable index 41)
		var buf *comObj
		hr, _, _ = syscall.SyscallN(sample.vtbl.methods[41], uintptr(unsafe.Pointer(sample)), uintptr(unsafe.Pointer(&buf)))
		comRelease(sample)
		if int32(hr) < 0 || buf == nil {
			continue
		}
		// IMFMediaBuffer::Lock (vtable index 3), Unlock (vtable index 4)
		var ptr *byte
		var maxLen, curLen uint32
		hr, _, _ = syscall.SyscallN(buf.vtbl.methods[3], uintptr(unsafe.Pointer(buf)), uintptr(unsafe.Pointer(&ptr)), uintptr(unsafe.Pointer(&maxLen)), uintptr(unsafe.Pointer(&curLen)))
		if int32(hr) >= 0 && ptr != nil && curLen >= 4 {
			raw := unsafe.Slice(ptr, curLen)
			cnt := int(curLen) / 2
			cnt = cnt - (cnt % 2)
			pcm := make([]float32, cnt)
			for i := 0; i < cnt; i++ {
				v := int16(binary.LittleEndian.Uint16(raw[i*2 : i*2+2]))
				pcm[i] = float32(v) / 32768.0
			}
			s.pending = append(s.pending, pcm...)
			_, _, _ = syscall.SyscallN(buf.vtbl.methods[4], uintptr(unsafe.Pointer(buf)))
		}
		comRelease(buf)
	}
	return written, nil
}

func (s *mfStream) SeekMs(ms int64) error {
	if ms < 0 {
		ms = 0
	}
	var guidNull windows.GUID
	pv := propVariant{vt: 20, val: ms * 10000} // VT_I8 = 20
	// IMFSourceReader::SetCurrentPosition (vtable index 8)
	hr, _, _ := syscall.SyscallN(
		s.reader.vtbl.methods[8],
		uintptr(unsafe.Pointer(s.reader)),
		uintptr(unsafe.Pointer(&guidNull)),
		uintptr(unsafe.Pointer(&pv)),
	)
	if int32(hr) < 0 {
		return errors.New("MF seek failed")
	}
	s.pending = nil
	s.posFrames = ms * int64(s.sampleRate) / 1000
	return nil
}

func (s *mfStream) Close() error {
	comRelease(s.reader)
	s.reader = nil
	if s.comInited {
		_, _, _ = procCoUninitialize.Call()
		s.comInited = false
	}
	if s.threadLocked {
		runtime.UnlockOSThread()
		s.threadLocked = false
	}
	return nil
}
