package audio

import (
	"context"
	"errors"
	"fmt"
	"io"
	"math"
	"math/rand"
	"os"
	"runtime/debug"
	"sync"
	"time"
)

type PlayMode string

const (
	ModeSequence PlayMode = "sequence"
	ModeShuffle  PlayMode = "shuffle"
	ModeRepeat   PlayMode = "repeat_one"
)

// Track represents any playable song (KuGou, NetEase, Local, Downloaded, Cloud, WebDAV).
type Track struct {
	ID           string            `json:"id"`
	Hash         string            `json:"hash"`
	Title        string            `json:"title"`
	Artist       string            `json:"artist"`
	AlbumName    string            `json:"albumName"`
	AlbumID      string            `json:"albumId"`
	AlbumAudioID string            `json:"albumAudioId"`
	CoverURL     string            `json:"coverUrl"`
	DurationMs   int64             `json:"durationMs"`
	Source       string            `json:"source"` // kugou | netease | local | downloaded | cloud | webdav
	LocalPath    string            `json:"localPath,omitempty"`
	StreamURL    string            `json:"streamUrl,omitempty"`
	WebDavPath   string            `json:"webDavPath,omitempty"`
	Quality      string            `json:"quality,omitempty"`
	Headers      map[string]string `json:"headers,omitempty"`
	MVHash       string            `json:"mvHash,omitempty"`
	ClimaxStart  int64             `json:"climaxStartMs,omitempty"`
	ClimaxEnd    int64             `json:"climaxEndMs,omitempty"`
}

// PlayerState is pushed to UI and Win32 desktop lyrics / SMTC.
type PlayerState struct {
	Playing        bool          `json:"playing"`
	Buffering      bool          `json:"buffering"`
	CurrentTrack   *Track        `json:"currentTrack"`
	CurrentIndex   int           `json:"currentIndex"`
	Queue          []Track       `json:"queue"`
	PositionMs     int64         `json:"positionMs"`
	DurationMs     int64         `json:"durationMs"`
	Mode           PlayMode      `json:"mode"`
	Quality        string        `json:"quality"`
	Effects        EffectsConfig `json:"effects"`
	SleepUntilUnix int64         `json:"sleepUntilUnix"`
	LastError      string        `json:"lastError,omitempty"`
}

// URLResolver resolves a playable URL or local path for a track before playback.
type URLResolver func(ctx context.Context, t Track, quality string) (string, map[string]string, error)

// Player manages playback lifecycle, DSP chain, queue, shuffle, sleep timer, and state callbacks.
type Player struct {
	mu            sync.RWMutex
	ctrlMu        sync.Mutex
	cacheDir      string
	resolver      URLResolver
	dsp           *DSPChain
	state         PlayerState
	shuffleOrder  []int
	shufflePos    int
	loudnessCache map[string]float64

	// active playback worker control
	playCancel    chan struct{}
	pauseCh       chan bool
	seekCh        chan int64
	workerDone    chan struct{}
	wantPaused    bool
	pendingSeekMs int64
	sleepTimer    *time.Timer
	sleepGen      uint64

	onState    func(PlayerState)
	onProgress func(posMs, durMs int64, playing bool)
	onTrackEnd func(t Track, listenedMs int64)
	onTrackSet func(t Track)
}

func NewPlayer(cacheDir string, resolver URLResolver) *Player {
	return &Player{
		cacheDir:      cacheDir,
		resolver:      resolver,
		dsp:           NewDSPChain(44100),
		loudnessCache: make(map[string]float64),
		state: PlayerState{
			CurrentIndex: -1,
			Mode:         ModeSequence,
			Quality:      "320",
			Effects:      DefaultEffectsConfig(),
		},
	}
}

func (p *Player) SetCallbacks(
	onState func(PlayerState),
	onProgress func(posMs, durMs int64, playing bool),
	onTrackSet func(t Track),
	onTrackEnd func(t Track, listenedMs int64),
) {
	p.mu.Lock()
	p.onState = onState
	p.onProgress = onProgress
	p.onTrackSet = onTrackSet
	p.onTrackEnd = onTrackEnd
	p.mu.Unlock()
}

func (p *Player) State() PlayerState {
	p.mu.RLock()
	defer p.mu.RUnlock()
	cp := p.state
	cp.Queue = append([]Track(nil), p.state.Queue...)
	if p.state.CurrentTrack != nil {
		t := *p.state.CurrentTrack
		cp.CurrentTrack = &t
	}
	return cp
}

func (p *Player) emitState() {
	st := p.State()
	p.mu.RLock()
	cb := p.onState
	p.mu.RUnlock()
	if cb != nil {
		cb(st)
	}
}

// RestoreQueue restores a previously saved queue, track, progress, and play mode
// without auto-starting playback. Clicking play later resumes from posMs.
func (p *Player) RestoreQueue(queue []Track, index int, posMs int64, mode PlayMode) {
	p.mu.Lock()
	if mode == ModeSequence || mode == ModeShuffle || mode == ModeRepeat {
		p.state.Mode = mode
	}
	if len(queue) == 0 {
		p.mu.Unlock()
		return
	}
	if index < 0 || index >= len(queue) {
		index = 0
	}
	track := queue[index]
	if posMs < 0 {
		posMs = 0
	}
	if track.DurationMs > 0 && posMs >= track.DurationMs-1000 {
		posMs = 0
	}
	p.state.Queue = append([]Track(nil), queue...)
	p.state.CurrentIndex = index
	p.state.CurrentTrack = &track
	p.state.Playing = false
	p.state.Buffering = false
	p.state.PositionMs = posMs
	p.state.DurationMs = track.DurationMs
	p.state.LastError = ""
	p.pendingSeekMs = posMs
	p.rebuildShuffleLocked(index)
	p.mu.Unlock()
}

func (p *Player) SetQueueAndPlay(queue []Track, index int) error {
	if len(queue) == 0 {
		return errors.New("播放列表为空")
	}
	if index < 0 || index >= len(queue) {
		index = 0
	}
	p.mu.Lock()
	p.state.Queue = append([]Track(nil), queue...)
	p.state.CurrentIndex = index
	p.pendingSeekMs = 0
	p.rebuildShuffleLocked(index)
	p.mu.Unlock()
	return p.playIndex(index)
}

func (p *Player) PlayTrack(t Track) error {
	p.mu.Lock()
	idx := -1
	for i, item := range p.state.Queue {
		if (t.Hash != "" && item.Hash == t.Hash) || (t.ID != "" && item.ID == t.ID) {
			idx = i
			break
		}
	}
	if idx < 0 {
		p.state.Queue = append(p.state.Queue, t)
		idx = len(p.state.Queue) - 1
	} else {
		p.state.Queue[idx] = t
	}
	p.state.CurrentIndex = idx
	p.pendingSeekMs = 0
	p.rebuildShuffleLocked(idx)
	p.mu.Unlock()
	return p.playIndex(idx)
}

func (p *Player) EnqueueNext(t Track) {
	p.mu.Lock()
	if len(p.state.Queue) == 0 || p.state.CurrentIndex < 0 {
		p.state.Queue = append(p.state.Queue, t)
	} else {
		ins := p.state.CurrentIndex + 1
		p.state.Queue = append(p.state.Queue, Track{})
		copy(p.state.Queue[ins+1:], p.state.Queue[ins:])
		p.state.Queue[ins] = t
	}
	p.rebuildShuffleLocked(p.state.CurrentIndex)
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) AppendToQueue(tracks []Track) {
	if len(tracks) == 0 {
		return
	}
	p.mu.Lock()
	p.state.Queue = append(p.state.Queue, tracks...)
	p.rebuildShuffleLocked(p.state.CurrentIndex)
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) RemoveFromQueue(index int) {
	p.mu.Lock()
	if index < 0 || index >= len(p.state.Queue) {
		p.mu.Unlock()
		return
	}
	removedCurrent := index == p.state.CurrentIndex
	wasPlaying := p.state.Playing || p.state.Buffering
	p.state.Queue = append(p.state.Queue[:index], p.state.Queue[index+1:]...)
	nextIdx := -1
	if index < p.state.CurrentIndex {
		p.state.CurrentIndex--
	} else if removedCurrent {
		if len(p.state.Queue) == 0 {
			p.state.CurrentIndex = -1
			p.state.CurrentTrack = nil
			p.state.Playing = false
			p.state.Buffering = false
			p.state.PositionMs = 0
			p.state.DurationMs = 0
		} else {
			if p.state.CurrentIndex >= len(p.state.Queue) {
				p.state.CurrentIndex = 0
			}
			nextIdx = p.state.CurrentIndex
			t := p.state.Queue[nextIdx]
			p.state.CurrentTrack = &t
		}
	}
	p.rebuildShuffleLocked(p.state.CurrentIndex)
	p.mu.Unlock()

	if removedCurrent {
		if nextIdx >= 0 && wasPlaying {
			_ = p.playIndex(nextIdx)
			return
		}
		p.stopWorker()
	}
	p.emitState()
}

func (p *Player) ClearQueue() {
	p.stopWorker()
	p.mu.Lock()
	p.state.Queue = nil
	p.state.CurrentIndex = -1
	p.state.CurrentTrack = nil
	p.state.Playing = false
	p.state.Buffering = false
	p.state.PositionMs = 0
	p.state.DurationMs = 0
	p.pendingSeekMs = 0
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) rebuildShuffleLocked(currentIdx int) {
	n := len(p.state.Queue)
	if n == 0 {
		p.shuffleOrder = nil
		p.shufflePos = 0
		return
	}
	order := make([]int, 0, n)
	for i := 0; i < n; i++ {
		if i != currentIdx {
			order = append(order, i)
		}
	}
	r := rand.New(rand.NewSource(time.Now().UnixNano()))
	r.Shuffle(len(order), func(i, j int) { order[i], order[j] = order[j], order[i] })
	if currentIdx >= 0 && currentIdx < n {
		p.shuffleOrder = append([]int{currentIdx}, order...)
	} else {
		p.shuffleOrder = order
	}
	p.shufflePos = 0
}

func (p *Player) Next() error {
	p.mu.Lock()
	n := len(p.state.Queue)
	if n == 0 {
		p.mu.Unlock()
		return nil
	}
	var next int
	switch p.state.Mode {
	case ModeShuffle:
		if len(p.shuffleOrder) != n {
			p.rebuildShuffleLocked(p.state.CurrentIndex)
		}
		p.shufflePos = (p.shufflePos + 1) % n
		next = p.shuffleOrder[p.shufflePos]
	default:
		next = (p.state.CurrentIndex + 1) % n
	}
	p.state.CurrentIndex = next
	p.mu.Unlock()
	return p.playIndex(next)
}

func (p *Player) Prev() error {
	p.mu.Lock()
	n := len(p.state.Queue)
	if n == 0 {
		p.mu.Unlock()
		return nil
	}
	var prev int
	switch p.state.Mode {
	case ModeShuffle:
		if len(p.shuffleOrder) != n {
			p.rebuildShuffleLocked(p.state.CurrentIndex)
		}
		p.shufflePos = (p.shufflePos - 1 + n) % n
		prev = p.shuffleOrder[p.shufflePos]
	default:
		prev = (p.state.CurrentIndex - 1 + n) % n
	}
	p.state.CurrentIndex = prev
	p.mu.Unlock()
	return p.playIndex(prev)
}

func (p *Player) TogglePlayPause() {
	p.mu.Lock()
	if p.playCancel == nil {
		idx := p.state.CurrentIndex
		if idx < 0 && len(p.state.Queue) > 0 {
			idx = 0
		}
		resumePos := p.pendingSeekMs
		p.pendingSeekMs = 0
		p.mu.Unlock()
		if idx >= 0 {
			_ = p.playIndexWithSeek(idx, resumePos)
		}
		return
	}
	if p.state.Buffering {
		p.wantPaused = !p.wantPaused
		ch := p.pauseCh
		wantPause := p.wantPaused
		p.mu.Unlock()
		if ch != nil {
			select {
			case ch <- wantPause:
			default:
			}
		}
		p.emitState()
		return
	}
	targetPlay := !p.state.Playing
	p.wantPaused = !targetPlay
	p.state.Playing = targetPlay
	ch := p.pauseCh
	p.mu.Unlock()
	if ch != nil {
		select {
		case ch <- !targetPlay:
		default:
		}
	}
	p.emitState()
}

func (p *Player) Pause() {
	p.mu.Lock()
	if !p.state.Playing && !p.state.Buffering {
		p.wantPaused = true
		p.mu.Unlock()
		return
	}
	p.wantPaused = true
	p.state.Playing = false
	ch := p.pauseCh
	p.mu.Unlock()
	if ch != nil {
		select {
		case ch <- true:
		default:
		}
	}
	p.emitState()
}

func (p *Player) SeekMs(ms int64) {
	if ms < 0 {
		ms = 0
	}
	p.mu.Lock()
	p.state.PositionMs = ms
	if p.playCancel == nil {
		p.pendingSeekMs = ms
	}
	ch := p.seekCh
	p.mu.Unlock()
	if ch != nil {
		select {
		case ch <- ms:
		default:
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- ms:
			default:
			}
		}
	}
	p.emitState()
}

func (p *Player) SetMode(mode PlayMode) {
	p.mu.Lock()
	p.state.Mode = mode
	if mode == ModeShuffle {
		p.rebuildShuffleLocked(p.state.CurrentIndex)
	}
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) SetQuality(q string) {
	p.mu.Lock()
	p.state.Quality = q
	p.mu.Unlock()
	p.emitState()
}

// UpdateCurrentTrackMeta updates metadata (cover, album, artist, etc.) of the currently playing track
// if it still matches matchKey, then broadcasts the updated state to UI subscribers.
func (p *Player) UpdateCurrentTrackMeta(matchKey string, updater func(t *Track)) {
	if matchKey == "" || updater == nil {
		return
	}
	p.mu.Lock()
	cur := p.state.CurrentTrack
	if cur == nil || (cur.Hash != matchKey && cur.ID != matchKey) {
		p.mu.Unlock()
		return
	}
	updated := *cur
	updater(&updated)
	p.state.CurrentTrack = &updated
	if p.state.CurrentIndex >= 0 && p.state.CurrentIndex < len(p.state.Queue) {
		qItem := p.state.Queue[p.state.CurrentIndex]
		if qItem.Hash == matchKey || qItem.ID == matchKey {
			p.state.Queue[p.state.CurrentIndex] = updated
		}
	}
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) UpdateEffects(cfg EffectsConfig) {
	p.dsp.UpdateConfig(cfg)
	p.mu.Lock()
	p.state.Effects = p.dsp.Config()
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) SetSleepTimer(minutes int) {
	p.mu.Lock()
	p.sleepGen++
	gen := p.sleepGen
	if p.sleepTimer != nil {
		p.sleepTimer.Stop()
		p.sleepTimer = nil
	}
	if minutes <= 0 {
		p.state.SleepUntilUnix = 0
		p.mu.Unlock()
		p.emitState()
		return
	}
	dur := time.Duration(minutes) * time.Minute
	p.state.SleepUntilUnix = time.Now().Add(dur).Unix()
	p.sleepTimer = time.AfterFunc(dur, func() {
		p.mu.Lock()
		if p.sleepGen != gen {
			p.mu.Unlock()
			return
		}
		p.state.SleepUntilUnix = 0
		p.mu.Unlock()
		p.Pause()
	})
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) stopWorker() {
	p.mu.Lock()
	cancel := p.playCancel
	done := p.workerDone
	p.playCancel = nil
	p.pauseCh = nil
	p.seekCh = nil
	p.workerDone = nil
	p.mu.Unlock()
	if cancel != nil {
		close(cancel)
	}
	if done != nil {
		select {
		case <-done:
		case <-time.After(800 * time.Millisecond):
		}
	}
}

func (p *Player) playIndex(index int) error {
	return p.playIndexWithSeek(index, 0)
}

func (p *Player) playIndexWithSeek(index int, initialSeekMs int64) error {
	p.ctrlMu.Lock()
	defer p.ctrlMu.Unlock()

	p.stopWorker()

	p.mu.Lock()
	if index < 0 || index >= len(p.state.Queue) {
		p.mu.Unlock()
		return errors.New("无效的曲目索引")
	}
	track := p.state.Queue[index]
	if initialSeekMs < 0 {
		initialSeekMs = 0
	}
	p.state.CurrentIndex = index
	p.state.CurrentTrack = &track
	p.state.Buffering = true
	p.state.Playing = false
	p.state.PositionMs = initialSeekMs
	p.state.DurationMs = track.DurationMs
	p.state.LastError = ""
	p.pendingSeekMs = 0
	quality := p.state.Quality
	onSet := p.onTrackSet

	cancel := make(chan struct{})
	pauseCh := make(chan bool, 4)
	seekCh := make(chan int64, 4)
	done := make(chan struct{})
	p.playCancel = cancel
	p.pauseCh = pauseCh
	p.seekCh = seekCh
	p.workerDone = done
	p.wantPaused = false
	p.mu.Unlock()

	p.emitState()
	if onSet != nil {
		go onSet(track)
	}

	go p.runPlaybackWorker(track, quality, initialSeekMs, cancel, pauseCh, seekCh, done)
	return nil
}

func (p *Player) runPlaybackWorker(track Track, quality string, initialSeekMs int64, cancel <-chan struct{}, pauseCh <-chan bool, seekCh <-chan int64, done chan struct{}) {
	defer close(done)
	defer func() {
		if r := recover(); r != nil {
			fmt.Fprintf(os.Stderr, "[PANIC] playback worker (%s): %v\n%s\n", track.Title, r, debug.Stack())
			p.setError(cancel, fmt.Sprintf("播放异常: %v", r))
		}
	}()

	src := track.LocalPath
	headers := track.Headers
	if src == "" {
		src = track.StreamURL
	}
	if src == "" && p.resolver != nil {
		ctx, ctxCancel := context.WithTimeout(context.Background(), 15*time.Second)
		go func() {
			select {
			case <-cancel:
				ctxCancel()
			case <-ctx.Done():
			}
		}()
		resolved, hdrs, err := p.resolver(ctx, track, quality)
		ctxCancel()
		if err != nil {
			select {
			case <-cancel:
				return
			default:
			}
			p.setError(cancel, "获取播放地址失败: "+err.Error())
			return
		}
		src = resolved
		if len(hdrs) > 0 {
			headers = hdrs
		}
	}
	select {
	case <-cancel:
		return
	default:
	}

	cacheKey := track.Hash
	if cacheKey == "" {
		cacheKey = track.ID
	}
	stream, localPath, err := OpenAudioSource(src, headers, p.cacheDir, cacheKey, cancel)
	if err != nil {
		select {
		case <-cancel:
			return
		default:
		}
		p.setError(cancel, "打开音频失败: "+err.Error())
		return
	}
	defer stream.Close()

	sr := stream.SampleRate()
	p.dsp.SetSampleRate(sr)
	p.dsp.Reset()

	// Async EBU R128 loudness normalization analysis
	if localPath != "" {
		go p.applyTrackLoudness(cacheKey, localPath)
	}

	out, err := NewWinMMOutput(sr)
	if err != nil {
		p.setError(cancel, "初始化音频输出失败: "+err.Error())
		return
	}
	defer out.Close()

	durMs := stream.DurationMs()
	if durMs <= 0 {
		durMs = track.DurationMs
	}
	var startPosMs int64
	if initialSeekMs > 0 && (durMs <= 0 || initialSeekMs < durMs-1000) {
		if err := stream.SeekMs(initialSeekMs); err == nil {
			startPosMs = stream.PositionMs()
			if startPosMs <= 0 {
				startPosMs = initialSeekMs
			}
		}
	}

	p.mu.Lock()
	startPaused := p.wantPaused
	p.state.Buffering = false
	p.state.Playing = !startPaused
	p.state.DurationMs = durMs
	p.state.PositionMs = startPosMs
	p.mu.Unlock()
	p.emitState()

	buf := make([]float32, 4096) // 2048 stereo frames (~46ms @ 44.1kHz)
	paused := startPaused
	if paused {
		out.Pause()
	}
	startPlay := time.Now()
	lastEmit := time.Now()
	completed := false

	for {
		select {
		case <-cancel:
			return
		case wantPause := <-pauseCh:
			paused = wantPause
			if paused {
				out.Pause()
			} else {
				out.Resume()
			}
		case seekMs := <-seekCh:
			out.Reset()
			p.dsp.Reset()
			_ = stream.SeekMs(seekMs)
			p.updateProgress(stream.PositionMs(), durMs, !paused)
		default:
		}

		if paused {
			select {
			case <-cancel:
				return
			case wantPause := <-pauseCh:
				paused = wantPause
				if !paused {
					out.Resume()
				}
			case seekMs := <-seekCh:
				out.Reset()
				p.dsp.Reset()
				_ = stream.SeekMs(seekMs)
				p.updateProgress(stream.PositionMs(), durMs, false)
			case <-time.After(30 * time.Millisecond):
			}
			continue
		}

		n, rerr := stream.ReadStereo(buf)
		if n > 0 {
			chunk := buf[:n]
			spd := p.dsp.Config().Speed
			if math.Abs(spd-1.0) >= 0.01 {
				chunk = TimeStretchWSOLA(chunk, spd, sr)
			}
			p.dsp.ProcessInterleaved(chunk)
			if werr := out.WriteStereoFloat32(chunk, cancel); werr != nil {
					p.setError(cancel, "音频输出中断: "+werr.Error())
				return
			}
			if time.Since(lastEmit) >= 40*time.Millisecond {
				lastEmit = time.Now()
				p.updateProgress(stream.PositionMs(), durMs, true)
			}
		}
		if rerr != nil {
			if errors.Is(rerr, io.EOF) {
				out.Drain(cancel)
				completed = true
			}
			break
		}
	}

	if completed {
		select {
		case <-cancel:
			return
		default:
		}
		listened := time.Since(startPlay).Milliseconds()
		p.mu.RLock()
		onEnd := p.onTrackEnd
		mode := p.state.Mode
		idx := p.state.CurrentIndex
		p.mu.RUnlock()
		if onEnd != nil {
			go onEnd(track, listened)
		}
		if mode == ModeRepeat {
			go func() { _ = p.playIndex(idx) }()
		} else {
			go func() { _ = p.Next() }()
		}
	}
}

func (p *Player) applyTrackLoudness(key, localPath string) {
	defer func() {
		if r := recover(); r != nil {
			fmt.Fprintf(os.Stderr, "[PANIC] loudness (%s): %v\n%s\n", localPath, r, debug.Stack())
		}
	}()
	p.mu.RLock()
	cached, ok := p.loudnessCache[key]
	p.mu.RUnlock()
	lufs := cached
	if !ok {
		val, err := AnalyzeFileLoudness(localPath)
		if err != nil {
			return
		}
		lufs = val
		p.mu.Lock()
		p.loudnessCache[key] = lufs
		p.mu.Unlock()
	}
	gainDB := RecommendedGainDB(lufs)
	p.mu.Lock()
	cur := p.state.CurrentTrack
	if cur == nil || (cur.Hash != key && cur.ID != key) {
		p.mu.Unlock()
		return
	}
	p.dsp.SetLoudnessGainDB(gainDB)
	p.state.Effects.LoudnessGainDB = gainDB
	p.mu.Unlock()
}

func (p *Player) updateProgress(posMs, durMs int64, playing bool) {
	p.mu.Lock()
	p.state.PositionMs = posMs
	if durMs > 0 {
		p.state.DurationMs = durMs
	}
	cb := p.onProgress
	p.mu.Unlock()
	if cb != nil {
		cb(posMs, durMs, playing)
	}
}

// setError 由播放 worker 在出错退出前调用：落错误态并解除本 worker 的控制句柄，
// 之后的 TogglePlayPause / SeekMs 才会走「无 worker」分支（重新起播 / 记录待定进度），
// 而不是向已不存在的 worker 发信号、把 Playing 置 true 却无声。
// 控制权已交给新一轮起播（或队列已清空）时直接返回，不用旧错误覆盖新状态。
func (p *Player) setError(cancel <-chan struct{}, msg string) {
	p.mu.Lock()
	if p.playCancel != cancel {
		p.mu.Unlock()
		return
	}
	p.state.Buffering = false
	p.state.Playing = false
	p.state.LastError = msg
	p.playCancel = nil
	p.pauseCh = nil
	p.seekCh = nil
	p.mu.Unlock()
	p.emitState()
}

func (p *Player) Close() {
	p.ctrlMu.Lock()
	defer p.ctrlMu.Unlock()
	p.stopWorker()
}
