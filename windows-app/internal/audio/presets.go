package audio

// EQBandCentersHz defines the 10 standard octave band centers matching Android.
var EQBandCentersHz = [10]float64{31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000}

// EQPreset is a named 10-band equalizer curve in millibels (-1200..+1200).
type EQPreset struct {
	Name   string  `json:"name"`
	Levels [10]int `json:"levels"`
}

// EffectProfile combines EQ, bass boost, and virtual surround settings.
type EffectProfile struct {
	Name             string  `json:"name"`
	Description      string  `json:"description"`
	EQLevels         [10]int `json:"eqLevels"`
	BassBoost        bool    `json:"bassBoost"`
	BassStrength     float64 `json:"bassStrength"`
	Surround         bool    `json:"surround"`
	SurroundStrength float64 `json:"surroundStrength"`
}

// EQPresets contains all 16 genre presets from Android audio_effect_presets.dart.
var EQPresets = []EQPreset{
	{Name: "平直", Levels: [10]int{0, 0, 0, 0, 0, 0, 0, 0, 0, 0}},
	{Name: "流行", Levels: [10]int{0, 100, 250, 350, 300, 150, 100, 150, 250, 250}},
	{Name: "摇滚", Levels: [10]int{400, 300, 100, -150, -200, -100, 200, 400, 450, 450}},
	{Name: "人声", Levels: [10]int{-250, -150, 0, 250, 450, 500, 350, 150, 0, -150}},
	{Name: "低音", Levels: [10]int{800, 700, 500, 250, 0, -100, -150, -200, -250, -300}},
	{Name: "古典", Levels: [10]int{300, 250, 150, 0, 0, 0, 100, 200, 250, 300}},
	{Name: "电子", Levels: [10]int{650, 500, 150, -100, -150, 0, 300, 500, 600, 700}},
	{Name: "舞曲", Levels: [10]int{500, 400, 150, 0, -150, -300, -150, 150, 350, 450}},
	{Name: "爵士", Levels: [10]int{250, 200, 100, 0, 100, 150, 100, 150, 250, 250}},
	{Name: "金属", Levels: [10]int{450, 300, 50, -200, -250, -150, 150, 350, 450, 500}},
	{Name: "民谣", Levels: [10]int{100, 150, 250, 300, 250, 150, 100, 100, 150, 200}},
	{Name: "嘻哈", Levels: [10]int{650, 550, 300, 50, -100, -100, 100, 250, 400, 450}},
	{Name: "乡村", Levels: [10]int{200, 250, 200, 50, -50, 0, 150, 250, 300, 250}},
	{Name: "蓝调", Levels: [10]int{200, 250, 150, 50, 100, 200, 250, 250, 200, 150}},
	{Name: "R&B", Levels: [10]int{550, 450, 200, 0, -100, -50, 150, 300, 350, 300}},
	{Name: "柔和", Levels: [10]int{0, 0, 50, 100, 200, 250, 200, 100, -50, -150}},
}

// EffectProfiles contains all 6 signature sound profiles matching Android.
var EffectProfiles = []EffectProfile{
	{
		Name: "全景环绕", Description: "声场展宽 + 轻低音，空间感拉满",
		EQLevels: [10]int{200, 150, 50, 0, -50, 0, 100, 200, 250, 200},
		BassBoost: true, BassStrength: 0.3, Surround: true, SurroundStrength: 0.85,
	},
	{
		Name: "3D丽音", Description: "均衡声场，细节通透氛围感",
		EQLevels: [10]int{150, 100, 50, 0, 100, 100, 50, 100, 150, 150},
		BassBoost: true, BassStrength: 0.2, Surround: true, SurroundStrength: 0.6,
	},
	{
		Name: "超重低音", Description: "低频大幅增强，节奏冲击力",
		EQLevels: [10]int{900, 800, 600, 250, 0, -100, -150, -200, -150, -100},
		BassBoost: true, BassStrength: 0.95,
	},
	{
		Name: "纯净人声", Description: "中频突出，人声干净靠前",
		EQLevels: [10]int{-200, -100, 50, 250, 450, 550, 400, 150, 0, -100},
	},
	{
		Name: "现场演唱会", Description: "环绕声场还原现场氛围",
		EQLevels: [10]int{300, 200, 80, -80, -150, 0, 200, 300, 350, 300},
		BassBoost: true, BassStrength: 0.35, Surround: true, SurroundStrength: 0.6,
	},
	{
		Name: "深夜舒缓", Description: "压低高频，夜间久听不累",
		EQLevels: [10]int{-100, 0, 100, 200, 250, 150, 50, -50, -150, -300},
		BassBoost: true, BassStrength: 0.15,
	},
}
