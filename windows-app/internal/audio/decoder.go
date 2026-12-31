package audio

import (
	"bytes"
	"context"
	"crypto/md5"
	"crypto/tls"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hajimehoshi/go-mp3"
	"github.com/jfreymuth/oggvorbis"
	"github.com/mewkiz/flac"
	"github.com/mewkiz/flac/frame"

	"ecellsmusic/internal/config"
)

var (
	playRedirectPolicy = func(r *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("too many redirects")
		}
		// Strip Basic Auth when redirected to an external CDN host (e.g. AList -> cloud drive CDN)
		if len(via) > 0 && !strings.EqualFold(r.URL.Host, via[0].URL.Host) {
			r.Header.Del("Authorization")
		}
		return nil
	}
	playHTTPClient = &http.Client{
		Transport:     &http.Transport{},
		Timeout:       2 * time.Minute,
		CheckRedirect: playRedirectPolicy,
	}
	playHTTPClientInsecure = &http.Client{
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
		},
		Timeout:       2 * time.Minute,
		CheckRedirect: playRedirectPolicy,
	}
)

// PCMStream is a decoded stereo float32 audio stream.
type PCMStream interface {
	SampleRate() int
	DurationMs() int64
	PositionMs() int64
	ReadStereo(dst []float32) (int, error) // returns number of float32 samples written (2 * frames)
	SeekMs(ms int64) error
	Close() error
}

// OpenAudioSource opens a local file or HTTP(S) audio URL (downloading into a seekable temp cache buffer for instant seeking & format sniffing).
// Closing cancel immediately aborts any in-flight HTTP download so track switching never stalls.
func OpenAudioSource(src string, headers map[string]string, cacheDir string, cacheKey string, cancel <-chan struct{}) (PCMStream, string, error) {
	localPath := src
	if strings.HasPrefix(src, "http://") || strings.HasPrefix(src, "https://") {
		p, err := fetchToPlayCache(src, headers, cacheDir, cacheKey, cancel)
		if err != nil {
			return nil, "", err
		}
		localPath = p
	}
	stream, err := OpenLocalFile(localPath)
	return stream, localPath, err
}

func fetchToPlayCache(rawURL string, headers map[string]string, cacheDir, cacheKey string, cancel <-chan struct{}) (string, error) {
	if cacheDir == "" {
		cacheDir = os.TempDir()
	}
	_ = os.MkdirAll(cacheDir, 0755)
	if cacheKey == "" {
		cacheKey = rawURL
	}
	sum := md5.Sum([]byte(cacheKey))
	safeKey := hex.EncodeToString(sum[:])
	ext := inferAudioExt(rawURL)
	target := filepath.Join(cacheDir, safeKey+ext)
	if info, err := os.Stat(target); err == nil && info.Size() > 4096 {
		return target, nil
	}

	ctx, ctxCancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer ctxCancel()
	if cancel != nil {
		go func() {
			select {
			case <-cancel:
				ctxCancel()
			case <-ctx.Done():
			}
		}()
	}

	req, err := http.NewRequestWithContext(ctx, "GET", rawURL, nil)
	if err != nil {
		return "", err
	}
	if strings.Contains(strings.ToLower(rawURL), "kugou") {
		req.Header.Set("User-Agent", config.KugouUserAgent)
	} else {
		req.Header.Set("User-Agent", config.NetEaseUA)
	}
	allowInsecure := false
	for k, v := range headers {
		if strings.EqualFold(k, "X-ECells-Insecure") {
			allowInsecure = v == "1" || strings.EqualFold(v, "true")
			continue
		}
		req.Header.Set(k, v)
	}
	client := playHTTPClient
	if allowInsecure {
		client = playHTTPClientInsecure
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", fmt.Errorf("download audio failed: HTTP %d", resp.StatusCode)
	}

	tmp := fmt.Sprintf("%s.%d.part", target, time.Now().UnixNano())
	f, err := os.Create(tmp)
	if err != nil {
		return "", err
	}
	if _, err := io.Copy(f, resp.Body); err != nil {
		_ = f.Close()
		_ = os.Remove(tmp)
		return "", err
	}
	_ = f.Close()
	_ = os.Remove(target)
	if err := os.Rename(tmp, target); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	return target, nil
}

func inferAudioExt(u string) string {
	clean := u
	if i := strings.IndexByte(clean, '?'); i >= 0 {
		clean = clean[:i]
	}
	ext := strings.ToLower(filepath.Ext(clean))
	switch ext {
	case ".mp3", ".flac", ".wav", ".ogg", ".m4a", ".aac", ".wma":
		return ext
	default:
		return ".mp3"
	}
}

// OpenLocalFile sniffs header bytes and opens the appropriate pure-Go or Media Foundation decoder.
func OpenLocalFile(path string) (PCMStream, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	hdr := make([]byte, 16)
	n, _ := f.Read(hdr)
	_, _ = f.Seek(0, io.SeekStart)
	hdr = hdr[:n]
	ext := strings.ToLower(filepath.Ext(path))

	closeOnErr := func(st PCMStream, err error) (PCMStream, error) {
		if err != nil {
			_ = f.Close()
		}
		return st, err
	}

	// Sniff magic headers first
	switch {
	case len(hdr) >= 4 && string(hdr[:4]) == "fLaC":
		return closeOnErr(openFLACStream(f))
	case len(hdr) >= 4 && string(hdr[:4]) == "RIFF":
		return closeOnErr(openWAVStream(f))
	case len(hdr) >= 4 && string(hdr[:4]) == "OggS":
		return closeOnErr(openOGGStream(f))
	case len(hdr) >= 8 && string(hdr[4:8]) == "ftyp":
		_ = f.Close()
		return openMediaFoundationStream(path)
	case ext == ".m4a" || ext == ".aac" || ext == ".wma" || ext == ".mp4":
		_ = f.Close()
		return openMediaFoundationStream(path)
	case ext == ".flac":
		return closeOnErr(openFLACStream(f))
	case ext == ".wav":
		return closeOnErr(openWAVStream(f))
	case ext == ".ogg":
		return closeOnErr(openOGGStream(f))
	default:
		stream, err := openMP3Stream(f)
		if err != nil {
			_ = f.Close()
			return openMediaFoundationStream(path)
		}
		return stream, nil
	}
}

// ---- MP3 Decoder (pure Go) ----

type mp3Stream struct {
	file       *os.File
	dec        *mp3.Decoder
	sampleRate int
	totalBytes int64
	posBytes   int64
	tmpBuf     []byte
}

func openMP3Stream(f *os.File) (PCMStream, error) {
	dec, err := mp3.NewDecoder(f)
	if err != nil {
		return nil, err
	}
	return &mp3Stream{
		file:       f,
		dec:        dec,
		sampleRate: dec.SampleRate(),
		totalBytes: dec.Length(),
		tmpBuf:     make([]byte, 8192),
	}, nil
}

func (s *mp3Stream) SampleRate() int { return s.sampleRate }
func (s *mp3Stream) DurationMs() int64 {
	if s.sampleRate <= 0 || s.totalBytes <= 0 {
		return 0
	}
	// go-mp3 outputs 16-bit stereo = 4 bytes per frame
	return (s.totalBytes / 4) * 1000 / int64(s.sampleRate)
}
func (s *mp3Stream) PositionMs() int64 {
	if s.sampleRate <= 0 {
		return 0
	}
	return (s.posBytes / 4) * 1000 / int64(s.sampleRate)
}

func (s *mp3Stream) ReadStereo(dst []float32) (int, error) {
	needBytes := len(dst) * 2 // 16-bit stereo -> 2 bytes per float32 sample
	if cap(s.tmpBuf) < needBytes {
		s.tmpBuf = make([]byte, needBytes)
	}
	buf := s.tmpBuf[:needBytes]
	n, err := s.dec.Read(buf)
	n = n - (n % 4)
	s.posBytes += int64(n)
	samples := n / 2
	for i := 0; i < samples; i++ {
		v := int16(binary.LittleEndian.Uint16(buf[i*2 : i*2+2]))
		dst[i] = float32(v) / 32768.0
	}
	return samples, err
}

func (s *mp3Stream) SeekMs(ms int64) error {
	if ms < 0 {
		ms = 0
	}
	target := (ms * int64(s.sampleRate) / 1000) * 4
	target = target - (target % 4)
	if s.totalBytes > 0 && target > s.totalBytes {
		target = s.totalBytes
	}
	pos, err := s.dec.Seek(target, io.SeekStart)
	if err == nil {
		s.posBytes = pos
	}
	return err
}

func (s *mp3Stream) Close() error { return s.file.Close() }

// ---- FLAC Decoder (pure Go) ----

type flacStream struct {
	file        *os.File
	stream      *flac.Stream
	sampleRate  int
	channels    int
	bps         int
	totalFrames int64
	posFrames   int64
	pending     []float32
}

func openFLACStream(f *os.File) (PCMStream, error) {
	st, err := flac.New(f)
	if err != nil {
		return nil, err
	}
	return &flacStream{
		file:        f,
		stream:      st,
		sampleRate:  int(st.Info.SampleRate),
		channels:    int(st.Info.NChannels),
		bps:         int(st.Info.BitsPerSample),
		totalFrames: int64(st.Info.NSamples),
	}, nil
}

func (s *flacStream) SampleRate() int { return s.sampleRate }
func (s *flacStream) DurationMs() int64 {
	if s.sampleRate <= 0 {
		return 0
	}
	return s.totalFrames * 1000 / int64(s.sampleRate)
}
func (s *flacStream) PositionMs() int64 {
	if s.sampleRate <= 0 {
		return 0
	}
	return s.posFrames * 1000 / int64(s.sampleRate)
}

func (s *flacStream) ReadStereo(dst []float32) (int, error) {
	written := 0
	scale := float32(math.Pow(2, float64(s.bps-1)))
	if scale <= 0 {
		scale = 32768.0
	}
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
		fr, err := s.stream.ParseNext()
		if err != nil {
			if written > 0 {
				return written, nil
			}
			return 0, err
		}
		s.decodeFrame(fr, scale)
	}
	return written, nil
}

func (s *flacStream) decodeFrame(fr *frame.Frame, scale float32) {
	if len(fr.Subframes) == 0 {
		return
	}
	n := len(fr.Subframes[0].Samples)
	buf := make([]float32, n*2)
	if len(fr.Subframes) == 1 {
		for i := 0; i < n; i++ {
			v := float32(fr.Subframes[0].Samples[i]) / scale
			buf[i*2] = v
			buf[i*2+1] = v
		}
	} else {
		for i := 0; i < n; i++ {
			buf[i*2] = float32(fr.Subframes[0].Samples[i]) / scale
			buf[i*2+1] = float32(fr.Subframes[1].Samples[i]) / scale
		}
	}
	s.pending = append(s.pending, buf...)
}

func (s *flacStream) SeekMs(ms int64) error {
	if ms < 0 {
		ms = 0
	}
	target := uint64(ms * int64(s.sampleRate) / 1000)
	s.pending = nil
	pos, err := s.stream.Seek(target)
	if err == nil {
		s.posFrames = int64(pos)
		return nil
	}
	// Fallback: reopen from start if FLAC lacks seektable
	if _, serr := s.file.Seek(0, io.SeekStart); serr != nil {
		return serr
	}
	st, serr := flac.New(s.file)
	if serr != nil {
		return serr
	}
	s.stream = st
	s.posFrames = 0
	return nil
}

func (s *flacStream) Close() error { return s.file.Close() }

// ---- OGG Vorbis Decoder (pure Go) ----

type oggStream struct {
	file       *os.File
	r          *oggvorbis.Reader
	sampleRate int
	channels   int
	total      int64
	pos        int64
	tmp        []float32
}

func openOGGStream(f *os.File) (PCMStream, error) {
	r, err := oggvorbis.NewReader(f)
	if err != nil {
		return nil, err
	}
	return &oggStream{
		file:       f,
		r:          r,
		sampleRate: r.SampleRate(),
		channels:   r.Channels(),
		total:      r.Length(),
		tmp:        make([]float32, 4096),
	}, nil
}

func (s *oggStream) SampleRate() int { return s.sampleRate }
func (s *oggStream) DurationMs() int64 {
	if s.sampleRate <= 0 || s.total <= 0 {
		return 0
	}
	return s.total * 1000 / int64(s.sampleRate)
}
func (s *oggStream) PositionMs() int64 {
	if s.sampleRate <= 0 {
		return 0
	}
	return s.pos * 1000 / int64(s.sampleRate)
}
func (s *oggStream) ReadStereo(dst []float32) (int, error) {
	if s.channels == 2 {
		n, err := s.r.Read(dst)
		n = n - (n % 2)
		s.pos += int64(n / 2)
		return n, err
	}
	ch := s.channels
	if ch <= 0 {
		ch = 1
	}
	frames := len(dst) / 2
	need := frames * ch
	if cap(s.tmp) < need {
		s.tmp = make([]float32, need)
	}
	n, err := s.r.Read(s.tmp[:need])
	gotFrames := n / ch
	if ch == 1 {
		for i := 0; i < gotFrames; i++ {
			v := s.tmp[i]
			dst[i*2] = v
			dst[i*2+1] = v
		}
	} else {
		for i := 0; i < gotFrames; i++ {
			dst[i*2] = s.tmp[i*ch]
			dst[i*2+1] = s.tmp[i*ch+1]
		}
	}
	s.pos += int64(gotFrames)
	return gotFrames * 2, err
}
func (s *oggStream) SeekMs(ms int64) error {
	if ms < 0 {
		ms = 0
	}
	target := ms * int64(s.sampleRate) / 1000
	if err := s.r.SetPosition(target); err != nil {
		return err
	}
	s.pos = target
	return nil
}
func (s *oggStream) Close() error { return s.file.Close() }

// ---- WAV/PCM Decoder (pure Go) ----

type wavStream struct {
	file       *os.File
	dataOffset int64
	dataSize   int64
	sampleRate int
	channels   int
	bps        int
	posBytes   int64
	tmp        []byte
}

func openWAVStream(f *os.File) (PCMStream, error) {
	var riffHdr [12]byte
	if _, err := io.ReadFull(f, riffHdr[:]); err != nil {
		return nil, err
	}
	if string(riffHdr[:4]) != "RIFF" || string(riffHdr[8:12]) != "WAVE" {
		return nil, errors.New("not a valid WAV file")
	}
	info, _ := f.Stat()
	var fileSize int64
	if info != nil {
		fileSize = info.Size()
	}
	var sr, ch, bps int
	var dataOff, dataSz int64
	pos := int64(12)
	var chunkHdr [8]byte
	for {
		if _, err := io.ReadFull(f, chunkHdr[:]); err != nil {
			break
		}
		id := string(chunkHdr[:4])
		sz := int64(binary.LittleEndian.Uint32(chunkHdr[4:8]))
		pos += 8
		if sz < 0 || (fileSize > 0 && pos+sz > fileSize+16) {
			break
		}
		if id == "fmt " && sz >= 16 {
			var fmtBuf [16]byte
			if _, err := io.ReadFull(f, fmtBuf[:]); err != nil {
				return nil, err
			}
			ch = int(binary.LittleEndian.Uint16(fmtBuf[2:4]))
			sr = int(binary.LittleEndian.Uint32(fmtBuf[4:8]))
			bps = int(binary.LittleEndian.Uint16(fmtBuf[14:16]))
			skip := sz - 16
			if sz%2 == 1 {
				skip++
			}
			if skip > 0 {
				if _, err := f.Seek(skip, io.SeekCurrent); err != nil {
					break
				}
			}
			pos += sz
			if sz%2 == 1 {
				pos++
			}
			continue
		}
		if id == "data" {
			dataOff = pos
			dataSz = sz
			break
		}
		skip := sz
		if sz%2 == 1 {
			skip++
		}
		if _, err := f.Seek(skip, io.SeekCurrent); err != nil {
			break
		}
		pos += skip
	}
	if sr == 0 || ch == 0 || dataOff == 0 || (bps != 16 && bps != 24) {
		return nil, errors.New("incomplete or unsupported WAV header")
	}
	_, _ = f.Seek(dataOff, io.SeekStart)
	return &wavStream{
		file: f, dataOffset: dataOff, dataSize: dataSz,
		sampleRate: sr, channels: ch, bps: bps, tmp: make([]byte, 8192),
	}, nil
}

func (s *wavStream) SampleRate() int { return s.sampleRate }
func (s *wavStream) bytesPerFrame() int64 {
	b := int64(s.channels * (s.bps / 8))
	if b <= 0 {
		return 4
	}
	return b
}
func (s *wavStream) DurationMs() int64 {
	return (s.dataSize / s.bytesPerFrame()) * 1000 / int64(s.sampleRate)
}
func (s *wavStream) PositionMs() int64 {
	return (s.posBytes / s.bytesPerFrame()) * 1000 / int64(s.sampleRate)
}
func (s *wavStream) ReadStereo(dst []float32) (int, error) {
	frames := len(dst) / 2
	bpf := int(s.bytesPerFrame())
	need := frames * bpf
	if cap(s.tmp) < need {
		s.tmp = make([]byte, need)
	}
	rem := s.dataSize - s.posBytes
	if rem <= 0 {
		return 0, io.EOF
	}
	if int64(need) > rem {
		need = int(rem)
	}
	n, err := s.file.Read(s.tmp[:need])
	n = n - (n % bpf)
	s.posBytes += int64(n)
	gotFrames := n / bpf
	for i := 0; i < gotFrames; i++ {
		off := i * bpf
		if s.bps == 16 {
			l := float32(int16(binary.LittleEndian.Uint16(s.tmp[off:off+2]))) / 32768.0
			r := l
			if s.channels >= 2 {
				r = float32(int16(binary.LittleEndian.Uint16(s.tmp[off+2:off+4]))) / 32768.0
			}
			dst[i*2] = l
			dst[i*2+1] = r
		} else if s.bps == 24 {
			read24 := func(b []byte) float32 {
				v := int32(b[0]) | int32(b[1])<<8 | int32(b[2])<<16
				if v&0x800000 != 0 {
					v |= ^0xffffff
				}
				return float32(v) / 8388608.0
			}
			l := read24(s.tmp[off : off+3])
			r := l
			if s.channels >= 2 {
				r = read24(s.tmp[off+3 : off+6])
			}
			dst[i*2] = l
			dst[i*2+1] = r
		}
	}
	return gotFrames * 2, err
}
func (s *wavStream) SeekMs(ms int64) error {
	if ms < 0 {
		ms = 0
	}
	target := (ms * int64(s.sampleRate) / 1000) * s.bytesPerFrame()
	if target > s.dataSize {
		target = s.dataSize
	}
	_, err := s.file.Seek(s.dataOffset+target, io.SeekStart)
	if err == nil {
		s.posBytes = target
	}
	return err
}
func (s *wavStream) Close() error { return s.file.Close() }

// AnalyzeFileLoudness decodes an audio file and computes its EBU R128 integrated LUFS.
func AnalyzeFileLoudness(path string) (float64, error) {
	st, err := OpenLocalFile(path)
	if err != nil {
		return TargetLoudnessLUFS, err
	}
	defer st.Close()
	meter := NewLoudnessMeter(st.SampleRate())
	buf := make([]float32, 4096)
	for {
		n, rerr := st.ReadStereo(buf)
		if n > 0 {
			meter.FeedStereo(buf[:n])
		}
		if rerr != nil {
			if errors.Is(rerr, io.EOF) {
				break
			}
			return TargetLoudnessLUFS, rerr
		}
	}
	lufs, _ := meter.IntegratedLUFS()
	return lufs, nil
}

// Keep bytes import used if needed for future in-memory probing
var _ = bytes.NewReader
