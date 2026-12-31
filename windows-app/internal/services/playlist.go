package services

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"ecellsmusic/internal/config"
	"ecellsmusic/internal/kugou"
)

type AddSongItem struct {
	Name      string `json:"name"`
	Hash      string `json:"hash"`
	AlbumID   string `json:"albumId"`
	MixSongID string `json:"mixSongId"`
}

func parseAddSongs(raw interface{}) []AddSongItem {
	arr, ok := raw.([]interface{})
	if !ok {
		return nil
	}
	out := make([]AddSongItem, 0, len(arr))
	for _, it := range arr {
		m, ok := it.(map[string]interface{})
		if !ok {
			continue
		}
		out = append(out, AddSongItem{
			Name:      asString(m["name"]),
			Hash:      asString(m["hash"]),
			AlbumID:   firstNonEmpty(asString(m["albumId"]), asString(m["album_id"])),
			MixSongID: firstNonEmpty(asString(m["mixSongId"]), asString(m["mixsongid"])),
		})
	}
	return out
}

func parseFileIDs(body map[string]interface{}, params map[string]string) []int64 {
	var out []int64
	if body != nil {
		if arr, ok := body["file_ids"].([]interface{}); ok {
			for _, v := range arr {
				if n, ok := asInt64(v); ok {
					out = append(out, n)
				}
			}
		}
	}
	if len(out) == 0 {
		raw := firstNonEmpty(params["fileids"], params["file_ids"])
		for _, part := range strings.Split(raw, ",") {
			if n, err := strconv.ParseInt(strings.TrimSpace(part), 10, 64); err == nil {
				out = append(out, n)
			}
		}
	}
	return out
}

func (e *Engine) collectPlaylist(ctx context.Context, sess kugou.Session, name, gid string) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	ct := time.Now().Unix()
	body := map[string]interface{}{
		"userid": sess.UserID, "token": sess.Token, "total_ver": 0,
		"name": name, "type": 1, "source": 1, "is_pri": 0,
		"list_create_userid": sess.UserID, "list_create_listid": "1",
		"list_create_gid": gid, "from_shupinmv": 0,
	}
	req := kugou.NewPost("/cloudlist.service/v5/add_list").
		Param("last_time", strconv.FormatInt(ct, 10)).Param("last_area", "gztx").
		Param("userid", sess.UserID).Param("token", sess.Token).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) createPlaylist(ctx context.Context, sess kugou.Session, name string, isPri int64) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	ct := time.Now().Unix()
	body := map[string]interface{}{
		"userid": sess.UserID, "token": sess.Token, "total_ver": 0,
		"name": name, "type": 0, "source": 1, "is_pri": isPri,
		"list_create_userid": sess.UserID, "list_create_listid": "1",
		"list_create_gid": "", "from_shupinmv": 0,
	}
	req := kugou.NewPost("/cloudlist.service/v5/add_list").
		Param("last_time", strconv.FormatInt(ct, 10)).Param("last_area", "gztx").
		Param("userid", sess.UserID).Param("token", sess.Token).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) deletePlaylist(ctx context.Context, sess kugou.Session, listid string) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	ct := time.Now().Unix()
	lid, _ := strconv.ParseInt(listid, 10, 64)
	dataBytes, _ := json.Marshal(map[string]interface{}{"listid": lid, "total_ver": 0, "type": 1})
	aesRes := kugou.PlaylistAESEncrypt(string(dataBytes))
	keyBytes, _ := json.Marshal(map[string]interface{}{"aes": aesRes.TempKey, "uid": sess.UserID, "token": sess.Token})
	p := strings.ToUpper(kugou.RSAEncryptPKCS1(string(keyBytes), true))

	req := kugou.NewPost("/v2/delete_list").
		Param("clienttime", strconv.FormatInt(ct, 10)).
		Param("key", kugou.CalcLoginKey(ct)).
		Param("last_area", "gztx").
		Param("clientver", kugou.ClientVer).
		Param("appid", kugou.AppID).
		Param("last_time", strconv.FormatInt(ct, 10)).
		Param("p", p).
		Router("cloudlist.service.kugou.com").
		WithRawBody(aesRes.CipherText)
	resp, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	if m, ok := resp.(map[string]interface{}); ok {
		enc := firstNonEmpty(asString(m["__raw_base64__"]), asString(m["data"]))
		if enc != "" {
			if decStr, derr := kugou.PlaylistAESDecrypt(enc, aesRes.TempKey); derr == nil {
				var dec interface{}
				if json.Unmarshal([]byte(decStr), &dec) == nil {
					return dec, nil
				}
			}
		}
	}
	return resp, nil
}

func (e *Engine) addTracks(ctx context.Context, sess kugou.Session, listid string, songs []AddSongItem) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	if len(songs) == 0 {
		return nil, errors.New("歌曲列表不能为空")
	}
	ct := time.Now().Unix()
	data := make([]map[string]interface{}, 0, len(songs))
	for _, s := range songs {
		aid, _ := strconv.ParseInt(s.AlbumID, 10, 64)
		mid, _ := strconv.ParseInt(s.MixSongID, 10, 64)
		data = append(data, map[string]interface{}{
			"number": 1, "name": s.Name, "hash": s.Hash, "size": 0, "sort": 0,
			"timelen": 0, "bitrate": 0, "album_id": aid, "mixsongid": mid,
		})
	}
	body := map[string]interface{}{
		"userid": sess.UserID, "token": sess.Token, "listid": listid,
		"list_ver": 0, "type": 0, "slow_upload": 1, "scene": "false;null", "data": data,
	}
	req := kugou.NewPost("/cloudlist.service/v6/add_song").
		Param("last_time", strconv.FormatInt(ct, 10)).Param("last_area", "gztx").
		Param("userid", sess.UserID).Param("token", sess.Token).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) removeTracks(ctx context.Context, sess kugou.Session, listid string, fileIDs []int64) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	data := make([]map[string]int64, 0, len(fileIDs))
	for _, fid := range fileIDs {
		data = append(data, map[string]int64{"fileid": fid})
	}
	body := map[string]interface{}{
		"listid": listid, "userid": sess.UserID, "data": data,
		"type": 0, "token": sess.Token, "list_ver": 0,
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/v4/delete_songs").Router("cloudlist.service.kugou.com").Body(body))
}

func (e *Engine) playlistInfo(ctx context.Context, sess kugou.Session, playlistID string) (interface{}, error) {
	body := map[string]interface{}{
		"data": []map[string]string{{"global_collection_id": playlistID}},
		"userid": sess.UserID, "token": sess.Token,
	}
	resp, err := kugou.Send(ctx, e.client, sess, kugou.NewPost("/v3/get_list_info").Router("pubsongs.kugou.com").Body(body))
	if err != nil {
		return nil, err
	}
	if arr, ok := resp.([]interface{}); ok && len(arr) > 0 {
		return arr[0], nil
	}
	return resp, nil
}

func (e *Engine) playlistTracks(ctx context.Context, sess kugou.Session, playlistID string, beginIdx, pagesize int64) (interface{}, error) {
	req := kugou.NewGet("/pubsongs/v2/get_other_list_file_nofilt").
		Param("area_code", "1").
		Param("begin_idx", strconv.FormatInt(beginIdx, 10)).
		Param("plat", "1").
		Param("type", "1").
		Param("mode", "1").
		Param("personal_switch", "1").
		Param("extend_fields", "abtags,hot_cmt,popularization").
		Param("pagesize", strconv.FormatInt(pagesize, 10)).
		Param("global_collection_id", playlistID)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) playlistSimilar(ctx context.Context, sess kugou.Session, ids string) (interface{}, error) {
	nowMs := time.Now().UnixMilli()
	var data []map[string]string
	for _, id := range strings.Split(ids, ",") {
		id = strings.TrimSpace(id)
		if id != "" {
			data = append(data, map[string]string{"global_collection_id": id})
		}
	}
	body := map[string]interface{}{
		"appid": kugou.AppID, "clientver": kugou.ClientVer, "clienttime": nowMs,
		"key": kugou.CalcLoginKey(nowMs), "userid": sess.UserID,
		"ugc": 1, "show_list": 1, "need_songs": 1, "data": data,
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/pubsongs/v1/kmr_get_similar_lists").Body(body))
}

// ---- External Playlist Import (NetEase & QQ Music) ----

type ExternalPlaylistResult struct {
	Success        bool     `json:"success"`
	ErrorMessage   string   `json:"errorMessage"`
	SourcePlatform string   `json:"sourcePlatform"`
	PlaylistName   string   `json:"playlistName"`
	SongNames      []string `json:"songNames"`
}

var (
	reExtractURL  = regexp.MustCompile(`(?i)https?://[^\s]+`)
	reNeID        = regexp.MustCompile(`(?i)(?:playlist|songlist)\?id=(\d+)`)
	reQQPathID    = regexp.MustCompile(`(?i)playlist/(\d+)`)
	reQQQueryID   = regexp.MustCompile(`(?i)[?&]id=(\d+)`)
)

func extractFirstURL(text string) string {
	if m := reExtractURL.FindString(text); m != "" {
		return strings.TrimSpace(m)
	}
	return strings.TrimSpace(text)
}

func (e *Engine) ParseExternalPlaylist(ctx context.Context, sourceText string) ExternalPlaylistResult {
	if strings.TrimSpace(sourceText) == "" {
		return ExternalPlaylistResult{ErrorMessage: "链接不能为空。"}
	}
	rawURL := extractFirstURL(sourceText)
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Host == "" {
		return ExternalPlaylistResult{ErrorMessage: "链接格式不正确。"}
	}
	host := strings.ToLower(parsed.Hostname())
	if strings.HasSuffix(host, "music.163.com") || host == "y.music.163.com" || host == "163cn.tv" {
		return e.parseNetEasePlaylist(ctx, parsed)
	}
	if strings.Contains(host, "y.qq.com") || strings.Contains(host, "qqmusic.qq.com") || strings.Contains(host, "music.qq.com") {
		return e.parseQQPlaylist(ctx, parsed)
	}
	return ExternalPlaylistResult{ErrorMessage: "暂只支持网易云和QQ音乐歌单链接。"}
}

func (e *Engine) parseNetEasePlaylist(ctx context.Context, u *url.URL) ExternalPlaylistResult {
	if strings.EqualFold(u.Hostname(), "163cn.tv") {
		req, err := http.NewRequestWithContext(ctx, "GET", u.String(), nil)
		if err == nil {
			if resp, rerr := e.client.Do(req); rerr == nil {
				_ = resp.Body.Close()
				if resp.Request != nil && resp.Request.URL != nil {
					u = resp.Request.URL
				}
			}
		}
	}
	pid := u.Query().Get("id")
	if pid == "" && u.Fragment != "" {
		if idx := strings.IndexByte(u.Fragment, '?'); idx >= 0 {
			if q, err := url.ParseQuery(u.Fragment[idx+1:]); err == nil {
				pid = q.Get("id")
			}
		}
	}
	if pid == "" {
		if m := reNeID.FindStringSubmatch(u.String()); len(m) > 1 {
			pid = m[1]
		}
	}
	if pid == "" {
		return ExternalPlaylistResult{ErrorMessage: "未在网易云链接中解析到歌单ID。"}
	}

	form := url.Values{"id": {pid}}
	req, _ := http.NewRequestWithContext(ctx, "POST", "https://music.163.com/api/v6/playlist/detail", strings.NewReader(form.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Referer", config.NetEaseReferer)
	req.Header.Set("User-Agent", config.NetEaseUA)
	resp, err := e.client.Do(req)
	if err != nil {
		return ExternalPlaylistResult{ErrorMessage: fmt.Sprintf("解析网易云歌单失败：%v", err)}
	}
	defer resp.Body.Close()
	var body map[string]interface{}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return ExternalPlaylistResult{ErrorMessage: "网易云响应格式异常。"}
	}
	pl, ok := body["playlist"].(map[string]interface{})
	if !ok {
		return ExternalPlaylistResult{ErrorMessage: "未找到歌单信息。"}
	}
	name := firstNonEmpty(asString(pl["name"]), "导入歌单")

	var trackIDs []int64
	if tids, ok := pl["trackIds"].([]interface{}); ok {
		for _, t := range tids {
			if tm, ok := t.(map[string]interface{}); ok {
				if id, ok := asInt64(tm["id"]); ok && id > 0 {
					trackIDs = append(trackIDs, id)
				}
			}
		}
	}

	var songs []string
	if len(trackIDs) > 0 {
		for i := 0; i < len(trackIDs); i += 400 {
			end := i + 400
			if end > len(trackIDs) {
				end = len(trackIDs)
			}
			var parts []string
			for _, id := range trackIDs[i:end] {
				parts = append(parts, fmt.Sprintf(`{"id":%d}`, id))
			}
			f := url.Values{"c": {"[" + strings.Join(parts, ",") + "]"}}
			dreq, _ := http.NewRequestWithContext(ctx, "POST", "https://music.163.com/api/v3/song/detail", strings.NewReader(f.Encode()))
			dreq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
			dreq.Header.Set("Referer", config.NetEaseReferer)
			dreq.Header.Set("User-Agent", config.NetEaseUA)
			dresp, derr := e.client.Do(dreq)
			if derr != nil {
				continue
			}
			var dm map[string]interface{}
			_ = json.NewDecoder(dresp.Body).Decode(&dm)
			_ = dresp.Body.Close()
			if sarr, ok := dm["songs"].([]interface{}); ok {
				for _, s := range sarr {
					if sm, ok := s.(map[string]interface{}); ok {
						if sn := strings.TrimSpace(asString(sm["name"])); sn != "" {
							songs = append(songs, sn)
						}
					}
				}
			}
		}
	} else if tracks, ok := pl["tracks"].([]interface{}); ok {
		for _, t := range tracks {
			if tm, ok := t.(map[string]interface{}); ok {
				if sn := strings.TrimSpace(asString(tm["name"])); sn != "" {
					songs = append(songs, sn)
				}
			}
		}
	}
	songs = dedupeStrings(songs)
	if len(songs) == 0 {
		return ExternalPlaylistResult{ErrorMessage: "网易云歌单未解析到歌曲名称，可能是私密歌单或接口受限。"}
	}
	return ExternalPlaylistResult{Success: true, SourcePlatform: "网易云", PlaylistName: name, SongNames: songs}
}

func (e *Engine) parseQQPlaylist(ctx context.Context, u *url.URL) ExternalPlaylistResult {
	var pid int64
	full := u.String()
	if m := reQQPathID.FindStringSubmatch(full); len(m) > 1 {
		pid, _ = strconv.ParseInt(m[1], 10, 64)
	}
	if pid == 0 {
		pid, _ = strconv.ParseInt(u.Query().Get("id"), 10, 64)
	}
	if pid == 0 {
		if m := reQQQueryID.FindStringSubmatch(full); len(m) > 1 {
			pid, _ = strconv.ParseInt(m[1], 10, 64)
		}
	}
	if pid <= 0 {
		return ExternalPlaylistResult{ErrorMessage: "未在QQ音乐链接中解析到歌单ID。"}
	}

	const pageSize int64 = 30
	title, total, firstSongs, ok := e.fetchQQPage(ctx, pid, 0, pageSize)
	if !ok || (len(firstSongs) == 0 && total <= 0) {
		return ExternalPlaylistResult{ErrorMessage: "QQ音乐歌单数据获取失败，请稍后重试。"}
	}
	if title == "" {
		title = "导入歌单"
	}
	if total > 10000 {
		total = 10000
	}
	all := append([]string{}, firstSongs...)
	pages := (total + pageSize - 1) / pageSize
	for p := int64(1); p < pages; p++ {
		begin := p * pageSize
		num := total - begin
		if num > pageSize {
			num = pageSize
		}
		if num <= 0 {
			break
		}
		_, _, ss, ok := e.fetchQQPage(ctx, pid, begin, num)
		if ok {
			all = append(all, ss...)
		}
	}
	all = dedupeStrings(all)
	if len(all) == 0 {
		return ExternalPlaylistResult{ErrorMessage: "QQ音乐歌单未解析到歌曲名称。"}
	}
	return ExternalPlaylistResult{Success: true, SourcePlatform: "QQ音乐", PlaylistName: title, SongNames: all}
}

func (e *Engine) fetchQQPage(ctx context.Context, pid, begin, num int64) (string, int64, []string, bool) {
	platforms := []string{"-1", "android", "iphone", "h5", "wxfshare", "iphone_wx", "windows"}
	for _, plat := range platforms {
		body := fmt.Sprintf(
			`{"req_0":{"module":"music.srfDissInfo.aiDissInfo","method":"uniform_get_Dissinfo","param":{"disstid":%d,"enc_host_uin":"","tag":1,"userinfo":1,"song_begin":%d,"song_num":%d}},"comm":{"g_tk":5381,"uin":0,"format":"json","platform":"%s"}}`,
			pid, begin, num, plat,
		)
		sign := BuildQQSign(body)
		endpoint := fmt.Sprintf("https://u6.y.qq.com/cgi-bin/musics.fcg?sign=%s&_=%d", sign, time.Now().UnixMilli())
		req, _ := http.NewRequestWithContext(ctx, "POST", endpoint, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		resp, err := e.client.Do(req)
		if err != nil {
			continue
		}
		raw, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			continue
		}
		var root map[string]interface{}
		if json.Unmarshal(raw, &root) != nil {
			continue
		}
		if c, ok := asInt64(root["code"]); !ok || c != 0 {
			continue
		}
		req0, _ := root["req_0"].(map[string]interface{})
		data, _ := req0["data"].(map[string]interface{})
		if data == nil {
			continue
		}
		title := ""
		var total int64
		if dir, ok := data["dirinfo"].(map[string]interface{}); ok {
			title = asString(dir["title"])
			total, _ = asInt64(dir["songnum"])
		}
		var songs []string
		if sl, ok := data["songlist"].([]interface{}); ok {
			for _, it := range sl {
				if sm, ok := it.(map[string]interface{}); ok {
					if n := strings.TrimSpace(asString(sm["name"])); n != "" {
						songs = append(songs, n)
					}
				}
			}
		}
		return title, total, songs, true
	}
	return "", 0, nil, false
}

// BuildQQSign computes QQ Music zzb signature matching rust/src/services/external_playlist.rs.
func BuildQQSign(param string) string {
	l1 := [16]int64{212, 45, 80, 68, 195, 163, 163, 203, 157, 220, 254, 91, 204, 79, 104, 6}
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="
	md5Upper := strings.ToUpper(kugou.MD5Str(param))
	if len(md5Upper) < 32 {
		return ""
	}
	sel := func(idxs []int) string {
		b := make([]byte, len(idxs))
		for i, idx := range idxs {
			b[i] = md5Upper[idx]
		}
		return string(b)
	}
	hexVal := func(c byte) int64 {
		switch {
		case c >= '0' && c <= '9':
			return int64(c - '0')
		case c >= 'A' && c <= 'F':
			return int64(c - 'A' + 10)
		case c >= 'a' && c <= 'f':
			return int64(c - 'a' + 10)
		default:
			return 0
		}
	}
	t1 := sel([]int{21, 4, 9, 26, 16, 20, 27, 30})
	t3 := sel([]int{18, 11, 3, 2, 1, 7, 6, 25})
	ls2 := make([]int64, 16)
	for i := 0; i < 16; i++ {
		x1 := hexVal(md5Upper[i*2])
		x2 := hexVal(md5Upper[i*2+1])
		ls2[i] = (x1 * 16) ^ x2 ^ l1[i]
	}
	var sb strings.Builder
	for i := 0; i < 6; i++ {
		if i == 5 {
			sb.WriteByte(alphabet[ls2[15]>>2])
			sb.WriteByte(alphabet[(ls2[15]&3)<<4])
		} else {
			x4 := ls2[i*3] >> 2
			x5 := (ls2[i*3+1] >> 4) ^ ((ls2[i*3] & 3) << 4)
			x6 := (ls2[i*3+2] >> 6) ^ ((ls2[i*3+1] & 15) << 2)
			x7 := 63 & ls2[i*3+2]
			sb.WriteByte(alphabet[x4])
			sb.WriteByte(alphabet[x5])
			sb.WriteByte(alphabet[x6])
			sb.WriteByte(alphabet[x7])
		}
	}
	t2 := strings.ReplaceAll(strings.ReplaceAll(sb.String(), "/", ""), "+", "")
	return "zzb" + strings.ToLower(t1+t2+t3)
}

func dedupeStrings(in []string) []string {
	seen := make(map[string]bool, len(in))
	out := make([]string, 0, len(in))
	for _, s := range in {
		if s != "" && !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	return out
}
