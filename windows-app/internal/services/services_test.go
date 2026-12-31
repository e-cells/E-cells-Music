package services

import (
	"encoding/json"
	"testing"
)

func TestParseKRCLyrics(t *testing.T) {
	sample := "[offset:0]\n[1000,2000]<0,500,0>你<500,1500,0>好世界\n[3500,1500]<0,1500,0>再见"
	lines := ParseLyrics(sample)
	if len(lines) != 2 {
		t.Fatalf("expected 2 lines, got %d", len(lines))
	}
	if lines[0].Text != "你好世界" || len(lines[0].Words) != 2 {
		t.Fatalf("unexpected first line: %+v", lines[0])
	}
	if lines[0].Words[1].TimeMs != 1500 || lines[0].Words[1].DurationMs != 1500 {
		t.Fatalf("unexpected word timing: %+v", lines[0].Words[1])
	}
}

func TestParseLRCSameTimeTranslation(t *testing.T) {
	lrc := "[00:01.50]Hello World\n[00:01.50]你好世界\n[00:05.00]Second Line"
	lines := ParseLyrics(lrc)
	if len(lines) != 2 {
		t.Fatalf("expected 2 merged lines, got %d", len(lines))
	}
	if lines[0].Text != "Hello World" || lines[0].Translation != "你好世界" {
		t.Fatalf("translation merge failed: %+v", lines[0])
	}
}

func TestParseIdentifyCandidates(t *testing.T) {
	resp := []interface{}{
		map[string]interface{}{
			"hash":       "aaa",
			"songname":   "Song B",
			"singername": "Singer B",
			"dist":       "0.25",
		},
		map[string]interface{}{
			"hash":       "bbb",
			"songname":   "Song A",
			"singername": "Singer A",
			"dist":       0.05,
		},
	}
	cands := ParseIdentifyCandidates(resp)
	if len(cands) != 2 || cands[0].Hash != "bbb" || cands[1].Hash != "aaa" {
		t.Fatalf("candidates sort/parse failed: %+v", cands)
	}
}

func TestQQSignAndURLExtract(t *testing.T) {
	u := extractFirstURL("分享歌单 https://music.163.com/playlist?id=12345 快来听")
	if u != "https://music.163.com/playlist?id=12345" {
		t.Fatalf("unexpected extracted url: %s", u)
	}
	sign := BuildQQSign(`{"req_0":{}}`)
	if len(sign) < 10 || sign[:3] != "zzb" {
		t.Fatalf("unexpected qq sign: %s", sign)
	}
}

func TestNetEaseSongItemJSONStringID(t *testing.T) {
	item := NetEaseSongItem{
		ID:     "1309073308",
		Hash:   "netease_1309073308",
		Title:  "新打工谣",
		Source: "netease",
		MVHash: "netease_mv_4909",
	}
	raw, err := json.Marshal(item)
	if err != nil {
		t.Fatalf("marshal failed: %v", err)
	}
	var decoded struct {
		ID     string `json:"id"`
		MVHash string `json:"mvHash"`
	}
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("unmarshal id as string failed: %v (raw=%s)", err, string(raw))
	}
	if decoded.ID != "1309073308" || decoded.MVHash != "netease_mv_4909" {
		t.Fatalf("unexpected decoded song: %+v", decoded)
	}
}

func TestNetEaseMVItemJSON(t *testing.T) {
	mv := NetEaseMVItem{
		ID:         "4909",
		MVHash:     "netease_mv_4909",
		Title:      "超级面对面访谈",
		Artist:     "周杰伦",
		CoverURL:   "http://example.com/c.jpg",
		DurationMs: 542060,
		PlayCount:  438003,
		Source:     "netease",
	}
	raw, err := json.Marshal(mv)
	if err != nil {
		t.Fatalf("marshal mv failed: %v", err)
	}
	var decoded NetEaseMVItem
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("unmarshal mv failed: %v", err)
	}
	if decoded.ID != "4909" || decoded.MVHash != "netease_mv_4909" || decoded.Source != "netease" {
		t.Fatalf("unexpected mv: %+v", decoded)
	}
}
