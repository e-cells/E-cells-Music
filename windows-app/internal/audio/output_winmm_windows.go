//go:build windows

package audio

import (
	"encoding/binary"
	"fmt"
	"runtime"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	modWinMM                = windows.NewLazySystemDLL("winmm.dll")
	procWaveOutOpen         = modWinMM.NewProc("waveOutOpen")
	procWaveOutPrepareHdr   = modWinMM.NewProc("waveOutPrepareHeader")
	procWaveOutUnprepareHdr = modWinMM.NewProc("waveOutUnprepareHeader")
	procWaveOutWrite        = modWinMM.NewProc("waveOutWrite")
	procWaveOutReset        = modWinMM.NewProc("waveOutReset")
	procWaveOutPause        = modWinMM.NewProc("waveOutPause")
	procWaveOutRestart      = modWinMM.NewProc("waveOutRestart")
	procWaveOutClose        = modWinMM.NewProc("waveOutClose")
)

const (
	waveMapper         = ^uintptr(0) // (UINT)-1
	waveFormatPCM      = 1
	whdrDone           = 0x00000001
	whdrPrepared       = 0x00000002
	waverrStillPlaying = 33
)

type waveFormatEx struct {
	wFormatTag      uint16
	nChannels       uint16
	nSamplesPerSec  uint32
	nAvgBytesPerSec uint32
	nBlockAlign     uint16
	wBitsPerSample  uint16
	cbSize          uint16
}

type waveHdr struct {
	lpData          uintptr
	dwBufferLength  uint32
	dwBytesRecorded uint32
	dwUser          uintptr
	dwFlags         uint32
	dwLoops         uint32
	lpNext          uintptr
	reserved        uintptr
}

const numWaveBuffers = 6

// WinMMOutput streams stereo 16-bit PCM to the Windows default audio device via winmm.dll.
// 100% compatible with Win7 SP1 ~ Win11 across x86 (32-bit), x64, and ARM64.
type WinMMOutput struct {
	mu         sync.Mutex
	handle     uintptr
	sampleRate int
	headers    [numWaveBuffers]waveHdr
	buffers    [numWaveBuffers][]byte
	inUse      [numWaveBuffers]bool
	nextIdx    int
	closed     bool
}

func NewWinMMOutput(sampleRate int) (*WinMMOutput, error) {
	if sampleRate <= 0 {
		sampleRate = 44100
	}
	wfx := waveFormatEx{
		wFormatTag:      waveFormatPCM,
		nChannels:       2,
		nSamplesPerSec:  uint32(sampleRate),
		wBitsPerSample:  16,
		nBlockAlign:     4,
		nAvgBytesPerSec: uint32(sampleRate) * 4,
		cbSize:          0,
	}
	var handle uintptr
	r, _, _ := procWaveOutOpen.Call(
		uintptr(unsafe.Pointer(&handle)),
		waveMapper,
		uintptr(unsafe.Pointer(&wfx)),
		0,
		0,
		0, // CALLBACK_NULL
	)
	if r != 0 {
		return nil, fmt.Errorf("waveOutOpen failed: mmresult=%d", r)
	}
	return &WinMMOutput{
		handle:     handle,
		sampleRate: sampleRate,
	}, nil
}

func (o *WinMMOutput) SampleRate() int {
	return o.sampleRate
}

// WriteStereoFloat32 converts float32 [-1,1] stereo samples to int16 and queues them to waveOut.
func (o *WinMMOutput) WriteStereoFloat32(samples []float32, stopCh <-chan struct{}) error {
	if len(samples) < 2 {
		return nil
	}
	byteLen := len(samples) * 2
	for {
		select {
		case <-stopCh:
			return nil
		default:
		}
		o.mu.Lock()
		if o.closed {
			o.mu.Unlock()
			return nil
		}
		idx := o.nextIdx
		if o.inUse[idx] {
			if atomic.LoadUint32(&o.headers[idx].dwFlags)&whdrDone == 0 {
				o.mu.Unlock()
				time.Sleep(6 * time.Millisecond)
				continue
			}
			_, _, _ = procWaveOutUnprepareHdr.Call(
				o.handle,
				uintptr(unsafe.Pointer(&o.headers[idx])),
				unsafe.Sizeof(o.headers[idx]),
			)
			o.inUse[idx] = false
		}

		if cap(o.buffers[idx]) < byteLen {
			o.buffers[idx] = make([]byte, byteLen)
		}
		buf := o.buffers[idx][:byteLen]
		for i, s := range samples {
			if s > 1.0 {
				s = 1.0
			} else if s < -1.0 {
				s = -1.0
			}
			v := int16(s * 32767.0)
			binary.LittleEndian.PutUint16(buf[i*2:i*2+2], uint16(v))
		}

		o.headers[idx] = waveHdr{
			lpData:         uintptr(unsafe.Pointer(&buf[0])),
			dwBufferLength: uint32(byteLen),
		}
		r1, _, _ := procWaveOutPrepareHdr.Call(
			o.handle,
			uintptr(unsafe.Pointer(&o.headers[idx])),
			unsafe.Sizeof(o.headers[idx]),
		)
		if r1 != 0 {
			o.mu.Unlock()
			return fmt.Errorf("waveOutPrepareHeader failed: %d", r1)
		}
		r2, _, _ := procWaveOutWrite.Call(
			o.handle,
			uintptr(unsafe.Pointer(&o.headers[idx])),
			unsafe.Sizeof(o.headers[idx]),
		)
		if r2 != 0 {
			_, _, _ = procWaveOutUnprepareHdr.Call(
				o.handle,
				uintptr(unsafe.Pointer(&o.headers[idx])),
				unsafe.Sizeof(o.headers[idx]),
			)
			o.mu.Unlock()
			return fmt.Errorf("waveOutWrite failed: %d", r2)
		}
		o.inUse[idx] = true
		o.nextIdx = (idx + 1) % numWaveBuffers
		o.mu.Unlock()
		return nil
	}
}

func (o *WinMMOutput) Pause() {
	o.mu.Lock()
	defer o.mu.Unlock()
	if !o.closed && o.handle != 0 {
		_, _, _ = procWaveOutPause.Call(o.handle)
	}
}

func (o *WinMMOutput) Resume() {
	o.mu.Lock()
	defer o.mu.Unlock()
	if !o.closed && o.handle != 0 {
		_, _, _ = procWaveOutRestart.Call(o.handle)
	}
}

func (o *WinMMOutput) unprepareAllLocked(h uintptr) {
	// Wait briefly for the Windows audio driver to finish marking buffers WHDR_DONE after waveOutReset.
	deadline := time.Now().Add(150 * time.Millisecond)
	for time.Now().Before(deadline) {
		allDone := true
		for i := 0; i < numWaveBuffers; i++ {
			if o.inUse[i] && atomic.LoadUint32(&o.headers[i].dwFlags)&whdrDone == 0 {
				allDone = false
				break
			}
		}
		if allDone {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	for i := 0; i < numWaveBuffers; i++ {
		if o.inUse[i] {
			_, _, _ = procWaveOutUnprepareHdr.Call(
				h,
				uintptr(unsafe.Pointer(&o.headers[i])),
				unsafe.Sizeof(o.headers[i]),
			)
			o.inUse[i] = false
		}
	}
	runtime.KeepAlive(o)
}

func (o *WinMMOutput) Reset() {
	o.mu.Lock()
	defer o.mu.Unlock()
	if !o.closed && o.handle != 0 {
		_, _, _ = procWaveOutReset.Call(o.handle)
		o.unprepareAllLocked(o.handle)
		o.nextIdx = 0
	}
}

func (o *WinMMOutput) Drain(stopCh <-chan struct{}) {
	for {
		select {
		case <-stopCh:
			return
		default:
		}
		o.mu.Lock()
		if o.closed {
			o.mu.Unlock()
			return
		}
		pending := false
		for i := 0; i < numWaveBuffers; i++ {
			if o.inUse[i] && atomic.LoadUint32(&o.headers[i].dwFlags)&whdrDone == 0 {
				pending = true
				break
			}
		}
		o.mu.Unlock()
		if !pending {
			return
		}
		time.Sleep(15 * time.Millisecond)
	}
}

func (o *WinMMOutput) Close() error {
	o.mu.Lock()
	if o.closed {
		o.mu.Unlock()
		return nil
	}
	o.closed = true
	h := o.handle
	o.handle = 0
	if h != 0 {
		_, _, _ = procWaveOutReset.Call(h)
		o.unprepareAllLocked(h)
		for attempt := 0; attempt < 5; attempt++ {
			r, _, _ := procWaveOutClose.Call(h)
			if r != waverrStillPlaying {
				break
			}
			time.Sleep(20 * time.Millisecond)
			o.unprepareAllLocked(h)
		}
		runtime.KeepAlive(o)
	}
	o.mu.Unlock()
	return nil
}
