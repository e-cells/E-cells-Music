package server

import (
	"strings"
	"testing"

	"ecellsmusic/internal/audio"
	"ecellsmusic/internal/services"
)

func TestResetLyricsForTrackClearsStaleLyricsOnTrackChange(t *testing.T) {
	s := &AppServer{sseClients: map[*sseClient]struct{}{}}
	c := &sseClient{ch: make(chan []byte, 8)}
	s.sseClients[c] = struct{}{}
	s.currentLyrics = []services.LyricLine{{TimeMs: 0, Text: "旧词"}}
	s.currentLyricsKey = "hash-old"

	// 换曲：旧词立即清空，并广播带 loading 的空歌词让客户端同步清掉
	s.resetLyricsForTrack(audio.Track{Hash: "hash-new", Title: "新曲", Artist: "歌手"})
	if len(s.currentLyrics) != 0 {
		t.Fatalf("expected stale lyrics cleared, got %d lines", len(s.currentLyrics))
	}
	select {
	case frame := <-c.ch:
		f := string(frame)
		if !strings.Contains(f, `"event":"lyrics"`) || !strings.Contains(f, `"loading":true`) || !strings.Contains(f, `"lines":[]`) {
			t.Fatalf("unexpected lyrics frame: %s", f)
		}
	default:
		t.Fatalf("expected a lyrics broadcast on track change")
	}

	// 新词到达后同曲续播/重播：不得清空、不得再广播（避免歌词闪断）
	s.currentLyrics = []services.LyricLine{{TimeMs: 0, Text: "新词"}}
	s.resetLyricsForTrack(audio.Track{Hash: "hash-new", Title: "新曲", Artist: "歌手"})
	if len(s.currentLyrics) != 1 {
		t.Fatalf("expected lyrics kept for the same track, got %d lines", len(s.currentLyrics))
	}
	select {
	case frame := <-c.ch:
		t.Fatalf("unexpected broadcast for same track: %s", frame)
	default:
	}
}
