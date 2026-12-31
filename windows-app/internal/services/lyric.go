package services

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"ecellsmusic/internal/kugou"
)

const lyricHost = "https://lyrics.kugou.com"

type LyricWord struct {
	TimeMs     int64  `json:"timeMs"`
	DurationMs int64  `json:"durationMs"`
	Text       string `json:"text"`
}

type LyricLine struct {
	TimeMs       int64       `json:"timeMs"`
	DurationMs   int64       `json:"durationMs"`
	Text         string      `json:"text"`
	Translation  string      `json:"translation,omitempty"`
	Romanization string      `json:"romanization,omitempty"`
	Words        []LyricWord `json:"words,omitempty"`
}

func (e *Engine) searchLyric(ctx context.Context, sess kugou.Session, hash, albumAudioID, keyword, man string) (interface{}, error) {
	req := kugou.NewGet("/v1/search").
		Base(lyricHost).
		Param("album_audio_id", firstNonEmpty(albumAudioID, "0")).
		Param("duration", "0").
		Param("hash", hash).
		Param("keyword", keyword).
		Param("lrctxt", "1").
		Param("man", firstNonEmpty(man, "no"))
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) getLyric(ctx context.Context, sess kugou.Session, id, accesskey, fmtName string, decode bool) (interface{}, error) {
	req := kugou.NewGet("/download").
		Base(lyricHost).
		Param("ver", "1").
		Param("client", "android").
		Param("id", id).
		Param("accesskey", accesskey).
		Param("fmt", fmtName).
		Param("charset", "utf8")
	raw, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	rawMap, _ := raw.(map[string]interface{})
	rawContent := ""
	var contentType int64
	if rawMap != nil {
		rawContent = asString(rawMap["content"])
		contentType, _ = asInt64(rawMap["contenttype"])
	}

	var decodedContent, decodedTrans string
	if decode {
		if rawContent != "" {
			if fmtName == "lrc" || contentType != 0 {
				if b, err := base64.StdEncoding.DecodeString(rawContent); err == nil {
					decodedContent = string(b)
				}
			} else {
				decodedContent = kugou.DecodeLyrics(rawContent)
			}
		}
		if rawMap != nil {
			if t := asString(rawMap["trans"]); t != "" {
				if b, err := base64.StdEncoding.DecodeString(t); err == nil {
					decodedTrans = string(b)
				}
			}
		}
	}

	lines := ParseLyrics(decodedContent)
	if decodedTrans != "" && len(lines) > 0 {
		transLines := ParseLyrics(decodedTrans)
		mergeTranslationByTime(lines, transLines)
	}

	return map[string]interface{}{
		"raw_content":        rawContent,
		"decoded_content":    decodedContent,
		"decoded_translation": decodedTrans,
		"lines":              lines,
		"raw":                raw,
	}, nil
}

var (
	reKrcLine   = regexp.MustCompile(`^\[\s*(-?\d+)\s*,\s*(-?\d+)\s*\](.*)$`)
	reKrcWord   = regexp.MustCompile(`<\s*(-?\d+)\s*,\s*(-?\d+)\s*,\s*(-?\d+)\s*>`)
	reLrcTag    = regexp.MustCompile(`\[(\d{1,3}):(\d{1,2})(?:\.(\d{1,3}))?\]`)
	reOffsetTag = regexp.MustCompile(`(?i)\[offset:\s*(-?\d+)\s*\]`)
	reLangTag   = regexp.MustCompile(`(?i)\[language:([A-Za-z0-9+/=]+)\]`)
)

// ParseLyrics parses KRC (with word timing & embedded language translations/romanizations) or LRC text.
func ParseLyrics(content string) []LyricLine {
	if strings.TrimSpace(content) == "" {
		return nil
	}
	norm := strings.TrimPrefix(content, "\uFEFF")
	norm = strings.ReplaceAll(norm, "\r\n", "\n")
	norm = strings.ReplaceAll(norm, "\r", "\n")

	offset := int64(0)
	if m := reOffsetTag.FindStringSubmatch(norm); len(m) > 1 {
		offset, _ = strconv.ParseInt(m[1], 10, 64)
	}

	lines := parseKRC(norm, offset)
	if len(lines) == 0 {
		lines = mergeSameTimeLRC(parseLRC(norm, offset))
	}
	if len(lines) == 0 {
		return nil
	}
	applyKRCLanguageVariants(lines, norm)
	return lines
}

func parseKRC(norm string, offset int64) []LyricLine {
	var lines []LyricLine
	for _, rawLine := range strings.Split(norm, "\n") {
		m := reKrcLine.FindStringSubmatch(strings.TrimSpace(rawLine))
		if len(m) < 4 {
			continue
		}
		start, err1 := strconv.ParseInt(m[1], 10, 64)
		dur, err2 := strconv.ParseInt(m[2], 10, 64)
		if err1 != nil || err2 != nil {
			continue
		}
		body := m[3]
		matches := reKrcWord.FindAllStringSubmatchIndex(body, -1)
		var words []LyricWord
		var textSB strings.Builder
		for i, loc := range matches {
			ws, _ := strconv.ParseInt(body[loc[2]:loc[3]], 10, 64)
			wd, _ := strconv.ParseInt(body[loc[4]:loc[5]], 10, 64)
			wordEnd := len(body)
			if i+1 < len(matches) {
				wordEnd = matches[i+1][0]
			}
			wt := body[loc[1]:wordEnd]
			if wt == "" {
				continue
			}
			t := start + ws + offset
			if t < 0 {
				t = 0
			}
			if wd < 0 {
				wd = 0
			}
			words = append(words, LyricWord{TimeMs: t, DurationMs: wd, Text: wt})
			textSB.WriteString(wt)
		}
		text := strings.TrimSpace(textSB.String())
		if text == "" {
			text = strings.TrimSpace(reKrcWord.ReplaceAllString(body, ""))
		}
		if text == "" {
			continue
		}
		t := start + offset
		if t < 0 {
			t = 0
		}
		if dur < 0 {
			dur = 0
		}
		lines = append(lines, LyricLine{
			TimeMs:     t,
			DurationMs: dur,
			Text:       text,
			Words:      words,
		})
	}
	sort.Slice(lines, func(i, j int) bool { return lines[i].TimeMs < lines[j].TimeMs })
	return lines
}

func parseLRC(norm string, offset int64) []LyricLine {
	var lines []LyricLine
	for _, rawLine := range strings.Split(norm, "\n") {
		rawLine = strings.TrimSpace(rawLine)
		if rawLine == "" {
			continue
		}
		tags := reLrcTag.FindAllStringSubmatch(rawLine, -1)
		if len(tags) == 0 {
			continue
		}
		text := strings.TrimSpace(reLrcTag.ReplaceAllString(rawLine, ""))
		if text == "" {
			continue
		}
		for _, tag := range tags {
			min, _ := strconv.ParseInt(tag[1], 10, 64)
			sec, _ := strconv.ParseInt(tag[2], 10, 64)
			ms := int64(0)
			if tag[3] != "" {
				frac := tag[3]
				if len(frac) == 1 {
					ms, _ = strconv.ParseInt(frac+"00", 10, 64)
				} else if len(frac) == 2 {
					ms, _ = strconv.ParseInt(frac+"0", 10, 64)
				} else {
					ms, _ = strconv.ParseInt(frac[:3], 10, 64)
				}
			}
			t := min*60000 + sec*1000 + ms + offset
			if t < 0 {
				t = 0
			}
			lines = append(lines, LyricLine{TimeMs: t, Text: text})
		}
	}
	sort.SliceStable(lines, func(i, j int) bool { return lines[i].TimeMs < lines[j].TimeMs })
	for i := range lines {
		if i+1 < len(lines) && lines[i+1].TimeMs > lines[i].TimeMs {
			lines[i].DurationMs = lines[i+1].TimeMs - lines[i].TimeMs
		} else {
			lines[i].DurationMs = 4000
		}
	}
	return lines
}

func mergeSameTimeLRC(lines []LyricLine) []LyricLine {
	if len(lines) < 2 {
		return lines
	}
	out := make([]LyricLine, 0, len(lines))
	for _, ln := range lines {
		if len(out) > 0 {
			last := &out[len(out)-1]
			if last.Translation == "" && ln.TimeMs == last.TimeMs && ln.Text != last.Text {
				last.Translation = ln.Text
				continue
			}
		}
		out = append(out, ln)
	}
	return out
}

func mergeTranslationByTime(lines []LyricLine, trans []LyricLine) {
	for i := range lines {
		for _, tl := range trans {
			diff := lines[i].TimeMs - tl.TimeMs
			if diff < 0 {
				diff = -diff
			}
			if diff <= 300 {
				lines[i].Translation = tl.Text
				break
			}
		}
	}
}

func applyKRCLanguageVariants(lines []LyricLine, norm string) {
	m := reLangTag.FindStringSubmatch(norm)
	if len(m) < 2 {
		return
	}
	raw, err := base64.StdEncoding.DecodeString(m[1])
	if err != nil {
		return
	}
	var payload struct {
		Content []struct {
			Type         int        `json:"type"`
			LyricContent [][]string `json:"lyricContent"`
		} `json:"content"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return
	}
	for _, c := range payload.Content {
		for i, parts := range c.LyricContent {
			if i >= len(lines) {
				break
			}
			joined := strings.TrimSpace(strings.Join(parts, ""))
			if joined == "" {
				continue
			}
			switch c.Type {
			case 0:
				if lines[i].Romanization == "" {
					lines[i].Romanization = joined
				}
			case 1:
				if lines[i].Translation == "" {
					lines[i].Translation = joined
				}
			}
		}
	}
}
