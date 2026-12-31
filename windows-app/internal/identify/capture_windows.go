//go:build windows

package identify

import (
	"encoding/binary"
	"errors"
	"math"
	"runtime"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Pure-Go WASAPI audio capture supporting both system loopback (what you hear)
// and microphone input on Windows 7 SP1 ~ Windows 11 across x86/x64/ARM64.
// Outputs 8000Hz / 16-bit signed LE / mono PCM as required by KuGou fingerprint API.

var (
	modOle32          = windows.NewLazySystemDLL("ole32.dll")
	procCoInitEx      = modOle32.NewProc("CoInitializeEx")
	procCoUninit      = modOle32.NewProc("CoUninitialize")
	procCoCreateInst  = modOle32.NewProc("CoCreateInstance")
	procCoTaskMemFree = modOle32.NewProc("CoTaskMemFree")

	clsidMMDeviceEnumerator = windows.GUID{Data1: 0xbcde0395, Data2: 0xe52f, Data3: 0x467c, Data4: [8]byte{0x8e, 0x3d, 0xc4, 0x57, 0x92, 0x91, 0x69, 0x2e}}
	iidIMMDeviceEnumerator  = windows.GUID{Data1: 0xa95664d2, Data2: 0x9614, Data3: 0x4f35, Data4: [8]byte{0xa7, 0x46, 0xde, 0x8d, 0xb6, 0x36, 0x17, 0xe6}}
	iidIAudioClient         = windows.GUID{Data1: 0x1cb9ad4c, Data2: 0xdbfa, Data3: 0x4c32, Data4: [8]byte{0xb1, 0x78, 0xc2, 0xf5, 0x68, 0xa7, 0x03, 0xb2}}
	iidIAudioCaptureClient  = windows.GUID{Data1: 0xc8adbd64, Data2: 0xe71e, Data3: 0x48a0, Data4: [8]byte{0xa4, 0xde, 0x18, 0x5c, 0x39, 0x5c, 0xd3, 0x17}}
)

const (
	eRender                        = 0
	eCapture                       = 1
	eConsole                       = 0
	audclntShareModeShared         = 0
	audclntStreamFlagsLoopback     = 0x00020000
	audclntBufferFlagsSilent       = 0x00000002
	waveFormatPCM                  = 1
	waveFormatIEEEFloat            = 3
	waveFormatExtensible           = 0xFFFE
)

type comVtbl struct{ m [32]uintptr }
type comObj struct{ vtbl *comVtbl }

func comRelease(o *comObj) {
	if o != nil {
		_, _, _ = syscall.SyscallN(o.vtbl.m[2], uintptr(unsafe.Pointer(o)))
	}
}

type waveFormatEx struct {
	wFormatTag      uint16
	nChannels       uint16
	nSamplesPerSec  uint32
	nAvgBytesPerSec uint32
	nBlockAlign     uint16
	wBitsPerSample  uint16
	cbSize          uint16
}

type waveFormatExt struct {
	format      waveFormatEx
	validBits   uint16
	channelMask uint32
	subFormat   windows.GUID
}

var ksDataFormatSubtypeIEEEFloat = windows.GUID{Data1: 0x00000003, Data2: 0x0000, Data3: 0x0010, Data4: [8]byte{0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}}

// Capturer continuously captures mono float32 audio into a ring buffer and snapshots 8kHz PCM.
type Capturer struct {
	ctrlMu     sync.Mutex
	mu         sync.Mutex
	running    bool
	source     string // "system" | "mic"
	sampleRate int
	monoRing   []float32
	stopCh     chan struct{}
	wg         sync.WaitGroup
}

func NewCapturer() *Capturer {
	return &Capturer{}
}

func (c *Capturer) Start(source string) error {
	c.ctrlMu.Lock()
	defer c.ctrlMu.Unlock()

	if source != "mic" {
		source = "system"
	}
	c.mu.Lock()
	if c.running && c.source == source {
		c.mu.Unlock()
		return nil
	}
	c.mu.Unlock()
	c.stopLocked()

	stopCh := make(chan struct{})
	errCh := make(chan error, 1)

	c.mu.Lock()
	c.running = true
	c.source = source
	c.monoRing = nil
	c.stopCh = stopCh
	c.wg.Add(1)
	c.mu.Unlock()

	go c.captureLoop(source, stopCh, errCh)
	err := <-errCh
	if err != nil {
		c.wg.Wait()
		c.mu.Lock()
		c.running = false
		c.stopCh = nil
		c.mu.Unlock()
	}
	return err
}

func (c *Capturer) Stop() {
	c.ctrlMu.Lock()
	defer c.ctrlMu.Unlock()
	c.stopLocked()
}

func (c *Capturer) stopLocked() {
	c.mu.Lock()
	if !c.running {
		c.mu.Unlock()
		return
	}
	ch := c.stopCh
	c.running = false
	c.stopCh = nil
	c.mu.Unlock()
	if ch != nil {
		close(ch)
	}
	c.wg.Wait()
}

func (c *Capturer) SnapshotPCM8k(durationMs int) ([]byte, error) {
	if durationMs <= 0 {
		durationMs = 6000
	}
	c.mu.Lock()
	sr := c.sampleRate
	if sr <= 0 || len(c.monoRing) == 0 {
		c.mu.Unlock()
		return nil, errors.New("尚未采集到有效音频数据")
	}
	want := sr * durationMs / 1000
	src := c.monoRing
	if len(src) > want {
		src = src[len(src)-want:]
	}
	copied := append([]float32(nil), src...)
	c.mu.Unlock()
	return ResampleMonoFloat32ToPCM8k(copied, sr), nil
}

func (c *Capturer) captureLoop(source string, stopCh <-chan struct{}, errCh chan<- error) {
	defer c.wg.Done()
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	hrCom, _, _ := procCoInitEx.Call(0, 0) // COINIT_MULTITHREADED
	if hrCom == 0 || hrCom == 1 {
		defer procCoUninit.Call()
	}

	var enumerator *comObj
	hr, _, _ := procCoCreateInst.Call(
		uintptr(unsafe.Pointer(&clsidMMDeviceEnumerator)),
		0,
		23, // CLSCTX_ALL
		uintptr(unsafe.Pointer(&iidIMMDeviceEnumerator)),
		uintptr(unsafe.Pointer(&enumerator)),
	)
	if int32(hr) < 0 || enumerator == nil {
		errCh <- errors.New("初始化 WASAPI 设备枚举器失败")
		return
	}
	defer comRelease(enumerator)

	flow := uintptr(eRender)
	flags := uintptr(audclntStreamFlagsLoopback)
	if source == "mic" {
		flow = eCapture
		flags = 0
	}

	var device *comObj
	// IMMDeviceEnumerator::GetDefaultAudioEndpoint (vtable index 4)
	hr, _, _ = syscall.SyscallN(enumerator.vtbl.m[4], uintptr(unsafe.Pointer(enumerator)), flow, eConsole, uintptr(unsafe.Pointer(&device)))
	if int32(hr) < 0 || device == nil {
		errCh <- errors.New("未找到可用的音频采集设备")
		return
	}
	defer comRelease(device)

	var audioClient *comObj
	// IMMDevice::Activate (vtable index 3)
	hr, _, _ = syscall.SyscallN(device.vtbl.m[3], uintptr(unsafe.Pointer(device)), uintptr(unsafe.Pointer(&iidIAudioClient)), 23, 0, uintptr(unsafe.Pointer(&audioClient)))
	if int32(hr) < 0 || audioClient == nil {
		errCh <- errors.New("激活 WASAPI 音频客户端失败")
		return
	}
	defer comRelease(audioClient)

	var wfx *waveFormatEx
	// IAudioClient::GetMixFormat (vtable index 8)
	hr, _, _ = syscall.SyscallN(audioClient.vtbl.m[8], uintptr(unsafe.Pointer(audioClient)), uintptr(unsafe.Pointer(&wfx)))
	if int32(hr) < 0 || wfx == nil {
		errCh <- errors.New("读取音频混音格式失败")
		return
	}
	defer procCoTaskMemFree.Call(uintptr(unsafe.Pointer(wfx)))

	sr := int(wfx.nSamplesPerSec)
	ch := int(wfx.nChannels)
	bps := int(wfx.wBitsPerSample)
	isFloat := wfx.wFormatTag == waveFormatIEEEFloat
	if wfx.wFormatTag == waveFormatExtensible {
		ext := (*waveFormatExt)(unsafe.Pointer(wfx))
		isFloat = ext.subFormat == ksDataFormatSubtypeIEEEFloat
	}

	// IAudioClient::Initialize (vtable index 3) — 1 second buffer (10,000,000 * 100ns)
	// On 32-bit x86 stdcall, each 64-bit REFERENCE_TIME argument occupies 2 32-bit stack slots.
	if unsafe.Sizeof(uintptr(0)) == 4 {
		hr, _, _ = syscall.SyscallN(
			audioClient.vtbl.m[3],
			uintptr(unsafe.Pointer(audioClient)),
			audclntShareModeShared,
			flags,
			10000000, 0,
			0, 0,
			uintptr(unsafe.Pointer(wfx)),
			0,
		)
	} else {
		hr, _, _ = syscall.SyscallN(
			audioClient.vtbl.m[3],
			uintptr(unsafe.Pointer(audioClient)),
			audclntShareModeShared,
			flags,
			10000000,
			0,
			uintptr(unsafe.Pointer(wfx)),
			0,
		)
	}
	if int32(hr) < 0 {
		errCh <- errors.New("WASAPI 初始化采集流失败")
		return
	}

	var capClient *comObj
	// IAudioClient::GetService (vtable index 14)
	hr, _, _ = syscall.SyscallN(audioClient.vtbl.m[14], uintptr(unsafe.Pointer(audioClient)), uintptr(unsafe.Pointer(&iidIAudioCaptureClient)), uintptr(unsafe.Pointer(&capClient)))
	if int32(hr) < 0 || capClient == nil {
		errCh <- errors.New("获取 WASAPI CaptureClient 失败")
		return
	}
	defer comRelease(capClient)

	// IAudioClient::Start (vtable index 10)
	hr, _, _ = syscall.SyscallN(audioClient.vtbl.m[10], uintptr(unsafe.Pointer(audioClient)))
	if int32(hr) < 0 {
		errCh <- errors.New("启动 WASAPI 采集失败")
		return
	}
	defer syscall.SyscallN(audioClient.vtbl.m[11], uintptr(unsafe.Pointer(audioClient))) // Stop

	c.mu.Lock()
	c.sampleRate = sr
	c.mu.Unlock()
	errCh <- nil

	maxSamples := sr * 20 // keep up to 20s rolling mono buffer
	ticker := time.NewTicker(20 * time.Millisecond)
	defer ticker.Stop()

	for {
		select {
		case <-stopCh:
			return
		case <-ticker.C:
			for {
				var packetLen uint32
				// IAudioCaptureClient::GetNextPacketSize (vtable index 5)
				hr, _, _ = syscall.SyscallN(capClient.vtbl.m[5], uintptr(unsafe.Pointer(capClient)), uintptr(unsafe.Pointer(&packetLen)))
				if int32(hr) < 0 || packetLen == 0 {
					break
				}
				var dataPtr *byte
				var numFrames, bufFlags uint32
				var devPos, qpcPos uint64
				// IAudioCaptureClient::GetBuffer (vtable index 3)
				hr, _, _ = syscall.SyscallN(
					capClient.vtbl.m[3],
					uintptr(unsafe.Pointer(capClient)),
					uintptr(unsafe.Pointer(&dataPtr)),
					uintptr(unsafe.Pointer(&numFrames)),
					uintptr(unsafe.Pointer(&bufFlags)),
					uintptr(unsafe.Pointer(&devPos)),
					uintptr(unsafe.Pointer(&qpcPos)),
				)
				if int32(hr) < 0 {
					break
				}
				if numFrames > 0 {
					mono := make([]float32, numFrames)
					if bufFlags&audclntBufferFlagsSilent == 0 && dataPtr != nil && ch > 0 && bps >= 16 {
						sampleBytes := bps / 8
						frameBytes := ch * sampleBytes
						raw := unsafe.Slice(dataPtr, int(numFrames)*frameBytes)
						for f := 0; f < int(numFrames); f++ {
							sum := float32(0)
							for k := 0; k < ch; k++ {
								off := f*frameBytes + k*sampleBytes
								switch {
								case isFloat && bps == 32:
									bits := binary.LittleEndian.Uint32(raw[off : off+4])
									sum += math.Float32frombits(bits)
								case !isFloat && bps == 32:
									v := int32(binary.LittleEndian.Uint32(raw[off : off+4]))
									sum += float32(v) / 2147483648.0
								case bps == 24:
									v := int32(raw[off]) | int32(raw[off+1])<<8 | int32(raw[off+2])<<16
									if v&0x800000 != 0 {
										v |= ^0xffffff
									}
									sum += float32(v) / 8388608.0
								case bps == 16:
									sum += float32(int16(binary.LittleEndian.Uint16(raw[off:off+2]))) / 32768.0
								}
							}
							mono[f] = sum / float32(ch)
						}
					}
					c.mu.Lock()
					c.monoRing = append(c.monoRing, mono...)
					if len(c.monoRing) > maxSamples {
						c.monoRing = c.monoRing[len(c.monoRing)-maxSamples:]
					}
					c.mu.Unlock()
				}
				// IAudioCaptureClient::ReleaseBuffer (vtable index 4)
				_, _, _ = syscall.SyscallN(capClient.vtbl.m[4], uintptr(unsafe.Pointer(capClient)), uintptr(numFrames))
			}
		}
	}
}

// ResampleMonoFloat32ToPCM8k downsamples mono float32 to 8000Hz 16-bit signed LE PCM.
func ResampleMonoFloat32ToPCM8k(in []float32, srcRate int) []byte {
	if len(in) == 0 || srcRate <= 0 {
		return nil
	}
	const dstRate = 8000
	ratio := float64(srcRate) / float64(dstRate)
	outLen := int(float64(len(in)) / ratio)
	if outLen <= 0 {
		return nil
	}
	out := make([]byte, outLen*2)
	for i := 0; i < outLen; i++ {
		// Box-filter anti-aliasing average across [srcStart, srcEnd)
		srcStart := int(float64(i) * ratio)
		srcEnd := int(float64(i+1) * ratio)
		if srcEnd <= srcStart {
			srcEnd = srcStart + 1
		}
		if srcEnd > len(in) {
			srcEnd = len(in)
		}
		sum := 0.0
		for j := srcStart; j < srcEnd; j++ {
			sum += float64(in[j])
		}
		val := sum / float64(srcEnd-srcStart)
		if val > 1.0 {
			val = 1.0
		} else if val < -1.0 {
			val = -1.0
		}
		s16 := int16(val * 32767.0)
		binary.LittleEndian.PutUint16(out[i*2:i*2+2], uint16(s16))
	}
	return out
}
