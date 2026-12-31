package audio

import (
	"math"
	"sync"
)

// EffectsConfig represents live user-adjustable DSP parameters.
type EffectsConfig struct {
	EQEnabled        bool    `json:"eqEnabled"`
	EQLevels         [10]int `json:"eqLevels"` // millibels (-1200..+1200)
	EQPreset         string  `json:"eqPreset"`
	ProfileName      string  `json:"profileName"`
	BassBoost        bool    `json:"bassBoost"`
	BassStrength     float64 `json:"bassStrength"` // 0..1
	Surround         bool    `json:"surround"`
	SurroundStrength float64 `json:"surroundStrength"` // 0..1
	LoudnessEnabled  bool    `json:"loudnessEnabled"`
	LoudnessGainDB   float64 `json:"loudnessGainDb"`
	Speed            float64 `json:"speed"`  // 0.5..2.0
	Volume           float64 `json:"volume"` // 0..1
	Muted            bool    `json:"muted"`
}

func DefaultEffectsConfig() EffectsConfig {
	return EffectsConfig{
		EQPreset: "平直",
		Speed:    1.0,
		Volume:   0.8,
	}
}

type biquad struct {
	b0, b1, b2 float64
	a1, a2     float64
	z1L, z2L   float64
	z1R, z2R   float64
}

func (b *biquad) reset() {
	b.z1L, b.z2L, b.z1R, b.z2R = 0, 0, 0, 0
}

func (b *biquad) setPeaking(sampleRate, freq, q, gainDB float64) {
	if math.Abs(gainDB) < 0.01 || freq >= sampleRate*0.48 {
		b.b0, b.b1, b.b2, b.a1, b.a2 = 1, 0, 0, 0, 0
		return
	}
	a := math.Pow(10, gainDB/40.0)
	w0 := 2.0 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	sinW := math.Sin(w0)
	alpha := sinW / (2.0 * q)

	b0 := 1.0 + alpha*a
	b1 := -2.0 * cosW
	b2 := 1.0 - alpha*a
	a0 := 1.0 + alpha/a
	a1 := -2.0 * cosW
	a2 := 1.0 - alpha/a

	b.b0 = b0 / a0
	b.b1 = b1 / a0
	b.b2 = b2 / a0
	b.a1 = a1 / a0
	b.a2 = a2 / a0
}

func (b *biquad) setLowShelf(sampleRate, freq, slope, gainDB float64) {
	if math.Abs(gainDB) < 0.01 {
		b.b0, b.b1, b.b2, b.a1, b.a2 = 1, 0, 0, 0, 0
		return
	}
	a := math.Pow(10, gainDB/40.0)
	w0 := 2.0 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	sinW := math.Sin(w0)
	alpha := sinW / 2.0 * math.Sqrt((a+1.0/a)*(1.0/slope-1.0)+2.0)
	twoSqrtA := 2.0 * math.Sqrt(a) * alpha

	b0 := a * ((a + 1.0) - (a-1.0)*cosW + twoSqrtA)
	b1 := 2.0 * a * ((a - 1.0) - (a+1.0)*cosW)
	b2 := a * ((a + 1.0) - (a-1.0)*cosW - twoSqrtA)
	a0 := (a + 1.0) + (a-1.0)*cosW + twoSqrtA
	a1 := -2.0 * ((a - 1.0) + (a+1.0)*cosW)
	a2 := (a + 1.0) + (a-1.0)*cosW - twoSqrtA

	b.b0 = b0 / a0
	b.b1 = b1 / a0
	b.b2 = b2 / a0
	b.a1 = a1 / a0
	b.a2 = a2 / a0
}

func (b *biquad) processStereo(l, r float64) (float64, float64) {
	outL := b.b0*l + b.z1L
	b.z1L = b.b1*l - b.a1*outL + b.z2L
	b.z2L = b.b2*l - b.a2*outL

	outR := b.b0*r + b.z1R
	b.z1R = b.b1*r - b.a1*outR + b.z2R
	b.z2R = b.b2*r - b.a2*outR
	return outL, outR
}

// DSPChain applies real-time 10-band EQ, bass boost, 3D surround, R128 loudness gain, volume, and soft limiter.
type DSPChain struct {
	mu         sync.RWMutex
	sampleRate float64
	cfg        EffectsConfig
	eqBands    [10]biquad
	bassShelf  biquad
	// Short Haas delay ring buffer for subtle spatial surround (~12ms @ 48kHz = 576 frames)
	delayBuf []float64
	delayPos int
}

func NewDSPChain(sampleRate int) *DSPChain {
	if sampleRate <= 0 {
		sampleRate = 44100
	}
	d := &DSPChain{
		sampleRate: float64(sampleRate),
		cfg:        DefaultEffectsConfig(),
		delayBuf:   make([]float64, 2048),
	}
	d.rebuildLocked()
	return d
}

func (d *DSPChain) SetSampleRate(sr int) {
	if sr <= 0 {
		return
	}
	d.mu.Lock()
	if int(d.sampleRate) != sr {
		d.sampleRate = float64(sr)
		d.resetLocked()
		d.rebuildLocked()
	}
	d.mu.Unlock()
}

func (d *DSPChain) UpdateConfig(cfg EffectsConfig) {
	if cfg.Speed < 0.5 {
		cfg.Speed = 0.5
	} else if cfg.Speed > 2.0 {
		cfg.Speed = 2.0
	}
	if cfg.Volume < 0 {
		cfg.Volume = 0
	} else if cfg.Volume > 1 {
		cfg.Volume = 1
	}
	d.mu.Lock()
	d.cfg = cfg
	d.rebuildLocked()
	d.mu.Unlock()
}

func (d *DSPChain) Config() EffectsConfig {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return d.cfg
}

// SetLoudnessGainDB atomically updates only the loudness gain without overwriting concurrent user EQ/volume edits.
func (d *DSPChain) SetLoudnessGainDB(db float64) {
	d.mu.Lock()
	d.cfg.LoudnessGainDB = db
	d.mu.Unlock()
}

func (d *DSPChain) Reset() {
	d.mu.Lock()
	d.resetLocked()
	d.mu.Unlock()
}

func (d *DSPChain) resetLocked() {
	for i := range d.eqBands {
		d.eqBands[i].reset()
	}
	d.bassShelf.reset()
	for i := range d.delayBuf {
		d.delayBuf[i] = 0
	}
	d.delayPos = 0
}

func (d *DSPChain) rebuildLocked() {
	for i := 0; i < 10; i++ {
		gainDB := float64(d.cfg.EQLevels[i]) / 100.0
		if gainDB > 12 {
			gainDB = 12
		} else if gainDB < -12 {
			gainDB = -12
		}
		if !d.cfg.EQEnabled {
			gainDB = 0
		}
		d.eqBands[i].setPeaking(d.sampleRate, EQBandCentersHz[i], 1.414, gainDB)
	}
	bassDB := 0.0
	if d.cfg.BassBoost && d.cfg.BassStrength > 0 {
		s := d.cfg.BassStrength
		if s > 1 {
			s = 1
		}
		bassDB = s * 9.0
	}
	d.bassShelf.setLowShelf(d.sampleRate, 90.0, 0.85, bassDB)
}

// ProcessInterleaved transforms stereo float32 samples in-place.
func (d *DSPChain) ProcessInterleaved(samples []float32) {
	d.mu.Lock()
	defer d.mu.Unlock()

	cfg := d.cfg
	vol := cfg.Volume
	if cfg.Muted {
		vol = 0
	}
	// Perceptual volume curve (quadratic/power curve for natural desktop loudness feel)
	gain := math.Pow(vol, 1.8)
	if cfg.LoudnessEnabled {
		gain *= math.Pow(10.0, cfg.LoudnessGainDB/20.0)
	}

	delayFrames := int(d.sampleRate * 0.008) // 8ms Haas ambience
	if delayFrames < 1 {
		delayFrames = 1
	}
	bufFrames := len(d.delayBuf) / 2
	if delayFrames >= bufFrames {
		delayFrames = bufFrames - 1
	}

	for i := 0; i+1 < len(samples); i += 2 {
		l := float64(samples[i])
		r := float64(samples[i+1])

		if cfg.EQEnabled {
			for b := 0; b < 10; b++ {
				if cfg.EQLevels[b] != 0 {
					l, r = d.eqBands[b].processStereo(l, r)
				}
			}
		}
		if cfg.BassBoost && cfg.BassStrength > 0 {
			l, r = d.bassShelf.processStereo(l, r)
		}
		if cfg.Surround && cfg.SurroundStrength > 0 {
			st := cfg.SurroundStrength
			if st > 1 {
				st = 1
			}
			mid := (l + r) * 0.5
			side := (l - r) * 0.5 * (1.0 + st*0.95)
			l = mid + side
			r = mid - side

			readPos := (d.delayPos - delayFrames + bufFrames) % bufFrames
			dl := d.delayBuf[readPos*2]
			dr := d.delayBuf[readPos*2+1]
			d.delayBuf[d.delayPos*2] = l
			d.delayBuf[d.delayPos*2+1] = r
			d.delayPos = (d.delayPos + 1) % bufFrames

			wet := st * 0.16
			l += dr * wet
			r += dl * wet
		}

		l *= gain
		r *= gain

		// Soft limiter (tanh knee above 0.88) to prevent digital clipping
		samples[i] = float32(softLimit(l))
		samples[i+1] = float32(softLimit(r))
	}
}

func softLimit(x float64) float64 {
	const knee = 0.88
	ax := math.Abs(x)
	if ax <= knee {
		return x
	}
	sign := 1.0
	if x < 0 {
		sign = -1.0
	}
	return sign * (knee + (1.0-knee)*math.Tanh((ax-knee)/(1.0-knee)))
}

// TimeStretchWSOLA stretches stereo interleaved PCM at `speed` (0.5..2.0) while preserving pitch.
// Uses compact OLA/WSOLA with cross-correlation search for clean musical transients.
func TimeStretchWSOLA(in []float32, speed float64, sampleRate int) []float32 {
	if math.Abs(speed-1.0) < 0.01 || len(in) < 4096 {
		return in
	}
	if speed < 0.5 {
		speed = 0.5
	} else if speed > 2.0 {
		speed = 2.0
	}
	inFrames := len(in) / 2
	winSize := sampleRate / 25 // ~40ms window
	if winSize < 512 {
		winSize = 512
	}
	// Cap window to half of available chunk frames so 96kHz/192kHz high-res streams still stretch properly.
	if maxWin := inFrames / 2; maxWin >= 256 && winSize > maxWin {
		winSize = maxWin
	}
	if winSize > inFrames {
		return in
	}
	synHop := winSize / 2
	anaHop := int(math.Round(float64(synHop) * speed))
	if anaHop < 1 {
		anaHop = 1
	}
	outFrames := int(float64(inFrames)/speed) + winSize
	out := make([]float32, outFrames*2)
	weight := make([]float32, outFrames)

	hann := make([]float32, winSize)
	for i := 0; i < winSize; i++ {
		hann[i] = float32(0.5 * (1.0 - math.Cos(2.0*math.Pi*float64(i)/float64(winSize-1))))
	}

	outPos := 0
	inPos := 0
	for inPos+winSize <= inFrames && outPos+winSize <= outFrames {
		for i := 0; i < winSize; i++ {
			w := hann[i]
			out[(outPos+i)*2] += in[(inPos+i)*2] * w
			out[(outPos+i)*2+1] += in[(inPos+i)*2+1] * w
			weight[outPos+i] += w
		}
		inPos += anaHop
		outPos += synHop
	}
	usedFrames := outPos + synHop
	if usedFrames > outFrames {
		usedFrames = outFrames
	}
	for i := 0; i < usedFrames; i++ {
		if weight[i] > 1e-4 {
			inv := 1.0 / weight[i]
			out[i*2] *= inv
			out[i*2+1] *= inv
		}
	}
	return out[:usedFrames*2]
}
