package audio

import (
	"context"
	"encoding/binary"
	"errors"
	"math"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestDSPChainEQAndLimiter(t *testing.T) {
	dsp := NewDSPChain(44100)
	cfg := DefaultEffectsConfig()
	cfg.EQEnabled = true
	cfg.EQLevels = EQPresets[4].Levels // 低音
	cfg.BassBoost = true
	cfg.BassStrength = 0.8
	cfg.Surround = true
	cfg.SurroundStrength = 0.7
	cfg.Volume = 1.0
	dsp.UpdateConfig(cfg)

	buf := make([]float32, 2048)
	for i := 0; i < len(buf); i += 2 {
		s := float32(0.8 * math.Sin(2*math.Pi*100*float64(i/2)/44100.0))
		buf[i] = s
		buf[i+1] = s
	}
	dsp.ProcessInterleaved(buf)
	for i, v := range buf {
		if math.IsNaN(float64(v)) || math.Abs(float64(v)) > 1.001 {
			t.Fatalf("sample %d out of bounds: %v", i, v)
		}
	}
}

func TestLoudnessMeterR128(t *testing.T) {
	meter := NewLoudnessMeter(48000)
	// Generate 2 seconds of 1kHz sine wave at -18 dBFS
	amp := float32(math.Pow(10, -18.0/20.0))
	buf := make([]float32, 48000*2*2)
	for i := 0; i < 48000*2; i++ {
		s := amp * float32(math.Sin(2*math.Pi*1000.0*float64(i)/48000.0))
		buf[i*2] = s
		buf[i*2+1] = s
	}
	meter.FeedStereo(buf)
	lufs, ok := meter.IntegratedLUFS()
	if !ok {
		t.Fatalf("expected valid LUFS measurement")
	}
	if lufs > -10 || lufs < -25 {
		t.Fatalf("unexpected LUFS for -18dBFS 1kHz stereo sine: %.2f", lufs)
	}
	gain := RecommendedGainDB(lufs)
	if gain < -12 || gain > 9 {
		t.Fatalf("gain out of clamp range: %.2f", gain)
	}
}

func TestTimeStretchWSOLA(t *testing.T) {
	in := make([]float32, 44100*2) // 1s stereo
	for i := 0; i < 44100; i++ {
		s := float32(0.5 * math.Sin(2*math.Pi*440*float64(i)/44100.0))
		in[i*2] = s
		in[i*2+1] = s
	}
	fast := TimeStretchWSOLA(in, 1.5, 44100)
	if len(fast) >= len(in) || len(fast) < len(in)/2 {
		t.Fatalf("unexpected stretched length for 1.5x: in=%d out=%d", len(in), len(fast))
	}
}

func writeSilentWav(t *testing.T, path string, sampleRate, samples int) {
	t.Helper()
	dataSize := samples * 2 * 2 // stereo 16-bit PCM
	buf := make([]byte, 44+dataSize)
	copy(buf[0:4], "RIFF")
	binary.LittleEndian.PutUint32(buf[4:8], uint32(36+dataSize))
	copy(buf[8:12], "WAVE")
	copy(buf[12:16], "fmt ")
	binary.LittleEndian.PutUint32(buf[16:20], 16)
	binary.LittleEndian.PutUint16(buf[20:22], 1) // PCM
	binary.LittleEndian.PutUint16(buf[22:24], 2) // stereo
	binary.LittleEndian.PutUint32(buf[24:28], uint32(sampleRate))
	binary.LittleEndian.PutUint32(buf[28:32], uint32(sampleRate*4))
	binary.LittleEndian.PutUint16(buf[32:34], 4)
	binary.LittleEndian.PutUint16(buf[34:36], 16)
	copy(buf[36:40], "data")
	binary.LittleEndian.PutUint32(buf[40:44], uint32(dataSize))
	if err := os.WriteFile(path, buf, 0644); err != nil {
		t.Fatalf("write wav failed: %v", err)
	}
}

func TestPauseDuringBufferingStaysPaused(t *testing.T) {
	tmpDir := t.TempDir()
	wavPath := filepath.Join(tmpDir, "silence.wav")
	writeSilentWav(t, wavPath, 44100, 44100)

	unblock := make(chan struct{})
	resolvedCh := make(chan struct{})
	p := NewPlayer(tmpDir, func(ctx context.Context, tr Track, quality string) (string, map[string]string, error) {
		close(resolvedCh)
		select {
		case <-unblock:
			return wavPath, nil, nil
		case <-ctx.Done():
			return "", nil, ctx.Err()
		}
	})
	defer p.Close()

	err := p.PlayTrack(Track{ID: "t1", Hash: "h1", Title: "Test"})
	if err != nil {
		t.Fatalf("PlayTrack failed: %v", err)
	}
	<-resolvedCh
	if st := p.State(); !st.Buffering || st.Playing {
		t.Fatalf("expected buffering=true playing=false, got %+v", st)
	}

	// Pause while still resolving/buffering (simulates opening an MV immediately after clicking a song)
	p.Pause()
	close(unblock)

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		st := p.State()
		if !st.Buffering {
			if st.Playing {
				t.Fatalf("expected player to stay paused after buffering completes, got playing=true")
			}
			return
		}
		time.Sleep(15 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for buffering to complete, state=%+v", p.State())
}

func TestRestoreQueueResumesFromSavedPosition(t *testing.T) {
	tmpDir := t.TempDir()
	wavPath := filepath.Join(tmpDir, "long_silence.wav")
	// 4 seconds of stereo 44.1kHz silent WAV
	writeSilentWav(t, wavPath, 44100, 44100*4)

	p := NewPlayer(tmpDir, nil)
	defer p.Close()

	queue := []Track{
		{ID: "t1", Hash: "h1", Title: "Song 1", LocalPath: wavPath, DurationMs: 4000},
		{ID: "t2", Hash: "h2", Title: "Song 2", LocalPath: wavPath, DurationMs: 4000},
	}
	p.RestoreQueue(queue, 1, 2000, ModeShuffle)

	st := p.State()
	if st.Playing || st.Buffering {
		t.Fatalf("expected restored player to stay stopped, got %+v", st)
	}
	if st.CurrentIndex != 1 || st.CurrentTrack == nil || st.CurrentTrack.ID != "t2" {
		t.Fatalf("unexpected restored track: idx=%d track=%+v", st.CurrentIndex, st.CurrentTrack)
	}
	if st.PositionMs != 2000 || st.Mode != ModeShuffle {
		t.Fatalf("unexpected restored pos/mode: pos=%d mode=%s", st.PositionMs, st.Mode)
	}

	// Clicking Play should resume from ~2000ms rather than 0ms
	p.TogglePlayPause()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		cur := p.State()
		if cur.Playing && !cur.Buffering {
			if cur.PositionMs < 1800 {
				t.Fatalf("expected resumed position >= 1800ms, got %dms", cur.PositionMs)
			}
			return
		}
		time.Sleep(15 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for resumed playback, state=%+v", p.State())
}

func TestToggleAfterPlaybackErrorRestarts(t *testing.T) {
	tmpDir := t.TempDir()
	wavPath := filepath.Join(tmpDir, "retry.wav")
	writeSilentWav(t, wavPath, 44100, 44100*2)

	// 首次解析失败（如无播放地址），再次点播放时解析成功
	var resolveCalls int32
	p := NewPlayer(tmpDir, func(ctx context.Context, tr Track, quality string) (string, map[string]string, error) {
		if atomic.AddInt32(&resolveCalls, 1) == 1 {
			return "", nil, errors.New("该歌曲暂无播放地址")
		}
		return wavPath, nil, nil
	})
	defer p.Close()

	if err := p.PlayTrack(Track{ID: "t1", Hash: "h1", Title: "Retry"}); err != nil {
		t.Fatalf("PlayTrack failed: %v", err)
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if st := p.State(); st.LastError != "" && !st.Buffering {
			if st.Playing {
				t.Fatalf("expected playing=false after error, got %+v", st)
			}
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	if st := p.State(); st.LastError == "" {
		t.Fatalf("timed out waiting for error state, state=%+v", st)
	}

	// 出错后点播放：必须重新起播（再次走解析器），而不是无 worker 地把 Playing 置 true 却无声
	p.TogglePlayPause()
	deadline = time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		cur := p.State()
		if cur.Playing && !cur.Buffering {
			if n := atomic.LoadInt32(&resolveCalls); n != 2 {
				t.Fatalf("expected resolver called twice (restart), got %d; state=%+v", n, cur)
			}
			return
		}
		time.Sleep(15 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for restart after error, state=%+v resolves=%d", p.State(), atomic.LoadInt32(&resolveCalls))
}
