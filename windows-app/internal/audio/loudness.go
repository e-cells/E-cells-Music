package audio

import (
	"math"
)

// TargetLoudnessLUFS is the standard streaming target (-14 LUFS).
const TargetLoudnessLUFS = -14.0

// LoudnessMeter implements ITU-R BS.1770-4 / EBU R128 integrated loudness measurement.
type LoudnessMeter struct {
	sampleRate int
	preFilter  biquad // Stage 1: high-shelf K-weighting (+4dB)
	rlbFilter  biquad // Stage 2: high-pass RLB weighting (~38Hz)

	blockFrames int
	stepFrames  int
	ringEnergy  []float64
	ringPos     int
	ringFilled  int
	stepCount   int
	blockPowers []float64
}

func NewLoudnessMeter(sampleRate int) *LoudnessMeter {
	if sampleRate <= 0 {
		sampleRate = 48000
	}
	m := &LoudnessMeter{
		sampleRate:  sampleRate,
		blockFrames: int(math.Round(float64(sampleRate) * 0.4)), // 400ms block
		stepFrames:  int(math.Round(float64(sampleRate) * 0.1)), // 100ms overlap hop
	}
	if m.blockFrames < 1 {
		m.blockFrames = 1
	}
	if m.stepFrames < 1 {
		m.stepFrames = 1
	}
	m.ringEnergy = make([]float64, m.blockFrames)
	m.initKWeighting(float64(sampleRate))
	return m
}

func (m *LoudnessMeter) initKWeighting(fs float64) {
	// Stage 1: ITU-R BS.1770 high-shelf filter (~1681.97Hz, +4dB, Q=0.707175)
	db := 3.999843853973347
	f0 := 1681.974450955533
	q := 0.7071752369554196
	k := math.Tan(math.Pi * f0 / fs)
	vh := math.Pow(10.0, db/20.0)
	vb := math.Pow(vh, 0.4996667741545416)
	a0 := 1.0 + k/q + k*k
	m.preFilter.b0 = (vh + vb*k/q + k*k) / a0
	m.preFilter.b1 = 2.0 * (k*k - vh) / a0
	m.preFilter.b2 = (vh - vb*k/q + k*k) / a0
	m.preFilter.a1 = 2.0 * (k*k - 1.0) / a0
	m.preFilter.a2 = (1.0 - k/q + k*k) / a0

	// Stage 2: RLB high-pass filter (~38.135Hz, Q=0.500327)
	f1 := 38.13547087602444
	q1 := 0.5003270373238773
	k1 := math.Tan(math.Pi * f1 / fs)
	a0h := 1.0 + k1/q1 + k1*k1
	m.rlbFilter.b0 = 1.0 / a0h
	m.rlbFilter.b1 = -2.0 / a0h
	m.rlbFilter.b2 = 1.0 / a0h
	m.rlbFilter.a1 = 2.0 * (k1*k1 - 1.0) / a0h
	m.rlbFilter.a2 = (1.0 - k1/q1 + k1*k1) / a0h
}

// FeedStereo adds interleaved stereo float32 samples into the loudness meter.
func (m *LoudnessMeter) FeedStereo(samples []float32) {
	for i := 0; i+1 < len(samples); i += 2 {
		l, r := m.preFilter.processStereo(float64(samples[i]), float64(samples[i+1]))
		l, r = m.rlbFilter.processStereo(l, r)
		energy := l*l + r*r

		m.ringEnergy[m.ringPos] = energy
		m.ringPos = (m.ringPos + 1) % m.blockFrames
		if m.ringFilled < m.blockFrames {
			m.ringFilled++
		}
		m.stepCount++
		if m.ringFilled == m.blockFrames && m.stepCount >= m.stepFrames {
			m.stepCount = 0
			sum := 0.0
			for _, e := range m.ringEnergy {
				sum += e
			}
			meanPower := sum / float64(m.blockFrames)
			m.blockPowers = append(m.blockPowers, meanPower)
		}
	}
}

// IntegratedLUFS computes gated EBU R128 integrated loudness.
func (m *LoudnessMeter) IntegratedLUFS() (float64, bool) {
	if len(m.blockPowers) == 0 {
		return TargetLoudnessLUFS, false
	}
	// Absolute gate at -70 LUFS
	absThresh := math.Pow(10.0, (-70.0+0.691)/10.0)
	sumAbs := 0.0
	cntAbs := 0
	for _, p := range m.blockPowers {
		if p > absThresh {
			sumAbs += p
			cntAbs++
		}
	}
	if cntAbs == 0 {
		return -70.0, false
	}
	ungatedLUFS := -0.691 + 10.0*math.Log10(sumAbs/float64(cntAbs))
	// Relative gate at ungated - 10 LU
	relThresh := math.Pow(10.0, (ungatedLUFS-10.0+0.691)/10.0)
	sumRel := 0.0
	cntRel := 0
	for _, p := range m.blockPowers {
		if p > absThresh && p > relThresh {
			sumRel += p
			cntRel++
		}
	}
	if cntRel == 0 {
		return ungatedLUFS, true
	}
	return -0.691 + 10.0*math.Log10(sumRel/float64(cntRel)), true
}

// RecommendedGainDB computes clamped gain (in dB) to normalize track to TargetLoudnessLUFS.
func RecommendedGainDB(lufs float64) float64 {
	if math.IsNaN(lufs) || math.IsInf(lufs, 0) {
		return 0
	}
	gain := TargetLoudnessLUFS - lufs
	if gain > 9.0 {
		gain = 9.0
	} else if gain < -12.0 {
		gain = -12.0
	}
	return gain
}
