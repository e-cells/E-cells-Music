package services

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"

	"ecellsmusic/internal/config"
)

// NetEaseSongItem is a normalized song entry returned by NetEase search.
type NetEaseSongItem struct {
	ID         string `json:"id"`
	Hash       string `json:"hash"`
	Title      string `json:"title"`
	Artist     string `json:"artist"`
	AlbumName  string `json:"albumName"`
	AlbumID    string `json:"albumId"`
	CoverURL   string `json:"coverUrl"`
	DurationMs int64  `json:"durationMs"`
	Source     string `json:"source"`
	MVHash     string `json:"mvHash,omitempty"`
}

// NetEaseMVItem is a normalized MV entry returned by NetEase MV search.
type NetEaseMVItem struct {
	ID         string `json:"id"`
	MVHash     string `json:"mvHash"`
	Title      string `json:"title"`
	Artist     string `json:"artist"`
	CoverURL   string `json:"coverUrl"`
	DurationMs int64  `json:"durationMs"`
	PlayCount  int64  `json:"playCount"`
	Source     string `json:"source"`
}

func (e *Engine) getNetEaseJSON(ctx context.Context, endpoint string) (map[string]interface{}, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", endpoint, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", config.NetEaseUA)
	req.Header.Set("Referer", config.NetEaseReferer)
	resp, err := e.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("netease api status %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	var m map[string]interface{}
	if err := json.Unmarshal(raw, &m); err != nil {
		return nil, err
	}
	return m, nil
}

// SearchNetEaseSongs mirrors music_api_search.dart searchNetEaseSongs.
func (e *Engine) SearchNetEaseSongs(ctx context.Context, keywords string, limit, offset int) ([]NetEaseSongItem, error) {
	if limit <= 0 {
		limit = 30
	}
	q := url.Values{
		"keywords": {keywords},
		"limit":    {strconv.Itoa(limit)},
		"offset":   {strconv.Itoa(offset)},
		"type":     {"1"},
	}
	searchJSON, err := e.getNetEaseJSON(ctx, config.NetEaseApiBase+"/search?"+q.Encode())
	if err != nil {
		return nil, err
	}
	var rawSongs []interface{}
	if res, ok := searchJSON["result"].(map[string]interface{}); ok {
		rawSongs, _ = res["songs"].([]interface{})
	} else {
		rawSongs, _ = searchJSON["songs"].([]interface{})
	}
	ids := make([]string, 0, len(rawSongs))
	for _, it := range rawSongs {
		if m, ok := it.(map[string]interface{}); ok {
			if id, ok := asInt64(m["id"]); ok && id > 0 {
				ids = append(ids, strconv.FormatInt(id, 10))
			}
		}
	}
	if len(ids) == 0 {
		return []NetEaseSongItem{}, nil
	}

	detailJSON, err := e.getNetEaseJSON(ctx, config.NetEaseApiBase+"/song/detail?ids="+strings.Join(ids, ","))
	if err != nil {
		return nil, err
	}
	songsList, _ := detailJSON["songs"].([]interface{})
	out := make([]NetEaseSongItem, 0, len(songsList))
	for _, it := range songsList {
		m, ok := it.(map[string]interface{})
		if !ok {
			continue
		}
		id, ok := asInt64(m["id"])
		if !ok || id <= 0 {
			continue
		}
		var artists []string
		if ar, ok := m["ar"].([]interface{}); ok {
			for _, a := range ar {
				if am, ok := a.(map[string]interface{}); ok {
					if name := asString(am["name"]); name != "" {
						artists = append(artists, name)
					}
				}
			}
		}
		albumName, albumID, coverURL := "", "", ""
		if al, ok := m["al"].(map[string]interface{}); ok {
			albumName = asString(al["name"])
			albumID = asString(al["id"])
			coverURL = asString(al["picUrl"])
		}
		dur, _ := asInt64(m["dt"])
		mvHash := ""
		if mvID, ok := asInt64(m["mv"]); ok && mvID > 0 {
			mvHash = fmt.Sprintf("netease_mv_%d", mvID)
		}
		out = append(out, NetEaseSongItem{
			ID:         strconv.FormatInt(id, 10),
			Hash:       fmt.Sprintf("netease_%d", id),
			Title:      asString(m["name"]),
			Artist:     strings.Join(artists, " / "),
			AlbumName:  albumName,
			AlbumID:    albumID,
			CoverURL:   coverURL,
			DurationMs: dur,
			Source:     "netease",
			MVHash:     mvHash,
		})
	}
	return out, nil
}

// SearchNetEaseMVs searches NetEase MVs via /search?type=1004.
func (e *Engine) SearchNetEaseMVs(ctx context.Context, keywords string, limit, offset int) ([]NetEaseMVItem, error) {
	if limit <= 0 {
		limit = 24
	}
	q := url.Values{
		"keywords": {keywords},
		"limit":    {strconv.Itoa(limit)},
		"offset":   {strconv.Itoa(offset)},
		"type":     {"1004"},
	}
	searchJSON, err := e.getNetEaseJSON(ctx, config.NetEaseApiBase+"/search?"+q.Encode())
	if err != nil {
		return nil, err
	}
	var rawMVs []interface{}
	if res, ok := searchJSON["result"].(map[string]interface{}); ok {
		rawMVs, _ = res["mvs"].([]interface{})
	}
	out := make([]NetEaseMVItem, 0, len(rawMVs))
	for _, it := range rawMVs {
		m, ok := it.(map[string]interface{})
		if !ok {
			continue
		}
		id, ok := asInt64(m["id"])
		if !ok || id <= 0 {
			continue
		}
		artist := asString(m["artistName"])
		if artist == "" {
			if ars, ok := m["artists"].([]interface{}); ok {
				var names []string
				for _, a := range ars {
					if am, ok := a.(map[string]interface{}); ok {
						if n := asString(am["name"]); n != "" {
							names = append(names, n)
						}
					}
				}
				artist = strings.Join(names, " / ")
			}
		}
		dur, _ := asInt64(m["duration"])
		pc, _ := asInt64(m["playCount"])
		idStr := strconv.FormatInt(id, 10)
		out = append(out, NetEaseMVItem{
			ID:         idStr,
			MVHash:     "netease_mv_" + idStr,
			Title:      asString(m["name"]),
			Artist:     artist,
			CoverURL:   asString(m["cover"]),
			DurationMs: dur,
			PlayCount:  pc,
			Source:     "netease",
		})
	}
	return out, nil
}

// GetNetEaseMVResolutions fetches available resolution bitrates (e.g. [1080, 720, 480, 240]) for a NetEase MV.
func (e *Engine) GetNetEaseMVResolutions(ctx context.Context, id string) ([]int, error) {
	id = strings.TrimPrefix(strings.TrimSpace(id), "netease_mv_")
	if id == "" {
		return nil, fmt.Errorf("missing mv id")
	}
	u := fmt.Sprintf("%s/mv/detail?mvid=%s", config.NetEaseApiBase, url.QueryEscape(id))
	res, err := e.getNetEaseJSON(ctx, u)
	if err != nil {
		return nil, err
	}
	seen := map[int]bool{}
	var out []int
	if data, ok := res["data"].(map[string]interface{}); ok {
		if brs, ok := data["brs"].([]interface{}); ok {
			for _, it := range brs {
				if m, ok := it.(map[string]interface{}); ok {
					if br, ok := asInt64(m["br"]); ok && br > 0 {
						v := int(br)
						if !seen[v] {
							seen[v] = true
							out = append(out, v)
						}
					}
				}
			}
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i] > out[j] })
	return out, nil
}

// GetNetEaseMVURL fetches playable MP4 stream URL for a NetEase MV ID and optional resolution r (e.g. 1080, 720, 480).
func (e *Engine) GetNetEaseMVURL(ctx context.Context, id string, r int) (string, int, error) {
	id = strings.TrimPrefix(strings.TrimSpace(id), "netease_mv_")
	if id == "" {
		return "", 0, fmt.Errorf("missing mv id")
	}
	u := fmt.Sprintf("%s/mv/url?id=%s", config.NetEaseApiBase, url.QueryEscape(id))
	if r > 0 {
		u += "&r=" + strconv.Itoa(r)
	}
	res, err := e.getNetEaseJSON(ctx, u)
	if err != nil {
		return "", 0, err
	}
	if data, ok := res["data"].(map[string]interface{}); ok {
		if s := asString(data["url"]); s != "" {
			actualR := r
			if rv, ok := asInt64(data["r"]); ok && rv > 0 {
				actualR = int(rv)
			}
			return s, actualR, nil
		}
	}
	return "", 0, fmt.Errorf("未获取到网易云 MV 播放地址")
}

// GetNetEaseSongURLStrict queries NetEase /song/url/v1 for a specific quality level without outer fallback.
func (e *Engine) GetNetEaseSongURLStrict(ctx context.Context, id string, level string) (string, error) {
	id = strings.TrimPrefix(id, "netease_")
	if level == "" {
		level = "exhigh"
	}
	u := fmt.Sprintf("%s/song/url/v1?id=%s&level=%s", config.NetEaseApiBase, url.QueryEscape(id), url.QueryEscape(level))
	res, err := e.getNetEaseJSON(ctx, u)
	if err != nil {
		return "", err
	}
	if arr, ok := res["data"].([]interface{}); ok && len(arr) > 0 {
		if m, ok := arr[0].(map[string]interface{}); ok {
			if s := asString(m["url"]); s != "" {
				return s, nil
			}
		}
	}
	return "", fmt.Errorf("level %s unavailable", level)
}

// GetNetEaseSongURL fetches playable stream URL for a NetEase song ID.
func (e *Engine) GetNetEaseSongURL(ctx context.Context, id string, level string) (string, error) {
	if s, err := e.GetNetEaseSongURLStrict(ctx, id, level); err == nil && s != "" {
		return s, nil
	}
	id = strings.TrimPrefix(id, "netease_")
	// Fallback direct outer URL
	return fmt.Sprintf("https://music.163.com/song/media/outer/url?id=%s.mp3", url.QueryEscape(id)), nil
}

// GetNetEaseLyric fetches LRC + translation lyrics for a NetEase track.
func (e *Engine) GetNetEaseLyric(ctx context.Context, id string) ([]LyricLine, string, error) {
	id = strings.TrimPrefix(id, "netease_")
	res, err := e.getNetEaseJSON(ctx, config.NetEaseApiBase+"/lyric?id="+url.QueryEscape(id))
	if err != nil {
		return nil, "", err
	}
	rawLrc, rawTrans := "", ""
	if lrc, ok := res["lrc"].(map[string]interface{}); ok {
		rawLrc = asString(lrc["lyric"])
	}
	if tlrc, ok := res["tlyric"].(map[string]interface{}); ok {
		rawTrans = asString(tlrc["lyric"])
	}
	lines := ParseLyrics(rawLrc)
	if rawTrans != "" && len(lines) > 0 {
		mergeTranslationByTime(lines, ParseLyrics(rawTrans))
	}
	return lines, rawLrc, nil
}
