package services

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"ecellsmusic/internal/config"
	"ecellsmusic/internal/kugou"
)

// AccountProfile stores one saved KuGou account for multi-account switching.
type AccountProfile struct {
	UserID   string        `json:"userid"`
	Nickname string        `json:"nickname"`
	Avatar   string        `json:"avatar"`
	IsVip    bool          `json:"is_vip"`
	Session  kugou.Session `json:"session"`
}

// Engine coordinates KuGou, NetEase, and external playlist services.
type Engine struct {
	client    *http.Client
	mu        sync.RWMutex
	refreshMu sync.Mutex
	session   kugou.Session
	store     *kugou.SessionStore
	dataDir   string
}

func NewEngine(dataDir string) *Engine {
	tr := &http.Transport{
		MaxIdleConns:        32,
		MaxIdleConnsPerHost: 8,
		IdleConnTimeout:     30 * time.Second,
	}
	client := &http.Client{
		Transport: tr,
		Timeout:   config.RequestTimeout,
	}
	store := kugou.NewSessionStore(dataDir)
	sess := store.Load()
	_ = store.Save(sess)
	return &Engine{
		client:  client,
		session: sess,
		store:   store,
		dataDir: dataDir,
	}
}

func (e *Engine) HTTPClient() *http.Client {
	return e.client
}

func (e *Engine) SessionSnapshot() kugou.Session {
	e.mu.RLock()
	defer e.mu.RUnlock()
	return e.session
}

func (e *Engine) SetSession(s kugou.Session) {
	s.Normalize()
	e.mu.Lock()
	e.session = s
	_ = e.store.Save(s)
	e.mu.Unlock()
}

func (e *Engine) SetSessionFields(userid, token, t1 string) {
	e.mu.Lock()
	if userid == "" || token == "" {
		e.session.Logout()
	} else {
		e.session.UpdateAuth(userid, token, "", "", t1)
	}
	_ = e.store.Save(e.session)
	e.mu.Unlock()
}

func (e *Engine) Logout() {
	e.mu.Lock()
	e.session.Logout()
	_ = e.store.Save(e.session)
	e.mu.Unlock()
}

func (e *Engine) PersistLogin(resp interface{}) kugou.Session {
	m, ok := resp.(map[string]interface{})
	if !ok {
		return e.SessionSnapshot()
	}
	userid := asString(m["userid"])
	token := asString(m["token"])
	if userid == "" || userid == "0" || token == "" {
		return e.SessionSnapshot()
	}
	vipType := asString(m["vip_type"])
	if vipType == "" {
		vipType = "0"
	}
	vipToken := asString(m["vip_token"])
	t1 := asString(m["t1"])

	e.mu.Lock()
	e.session.UpdateAuth(userid, token, vipType, vipToken, t1)
	_ = e.store.Save(e.session)
	snap := e.session
	e.mu.Unlock()
	return snap
}

func isSessionInvalidResponse(v interface{}) bool {
	m, ok := v.(map[string]interface{})
	if !ok {
		return false
	}
	st, okSt := asInt64(m["status"])
	if !okSt || st != 0 {
		return false
	}
	ec, okEC := asInt64(m["error_code"])
	if !okEC {
		ec, okEC = asInt64(m["errcode"])
	}
	return okEC && ec >= 20000 && ec < 20100
}

// Request dispatches a KuGou engine route with automatic token refresh & retry on 20xxx errors.
func (e *Engine) Request(ctx context.Context, method, path string, params map[string]string, body map[string]interface{}) (interface{}, error) {
	if params == nil {
		params = make(map[string]string)
	}
	for k, v := range body {
		if _, exists := params[k]; !exists {
			if s := asString(v); s != "" {
				params[k] = s
			}
		}
	}

	sess := e.SessionSnapshot()
	res, err := e.dispatch(ctx, sess, strings.ToUpper(method), path, params, body)
	if err != nil {
		return nil, err
	}

	if !isSessionInvalidResponse(res) || strings.HasPrefix(path, "/login/") || strings.HasPrefix(path, "/captcha/") {
		return res, nil
	}

	e.refreshMu.Lock()
	cur := e.SessionSnapshot()
	if cur.Token != sess.Token || cur.UserID != sess.UserID {
		e.refreshMu.Unlock()
		return e.dispatch(ctx, cur, strings.ToUpper(method), path, params, body)
	}
	refreshed, rerr := e.refreshToken(ctx, sess)
	var newSess kugou.Session
	if rerr == nil {
		newSess = e.PersistLogin(refreshed)
	}
	e.refreshMu.Unlock()
	if rerr == nil {
		return e.dispatch(ctx, newSess, strings.ToUpper(method), path, params, body)
	}
	return res, nil
}

func (e *Engine) dispatch(ctx context.Context, sess kugou.Session, method, path string, params map[string]string, body map[string]interface{}) (interface{}, error) {
	switch method + " " + path {
	// ---- Login & Auth ----
	case "POST /captcha/sent":
		return e.sendSMSCode(ctx, sess, params["mobile"])
	case "POST /login/cellphone":
		resp, err := e.loginByMobile(ctx, sess, params["mobile"], params["code"], params["userid"])
		if err == nil {
			e.PersistLogin(resp)
		}
		return resp, err
	case "POST /login/token":
		resp, err := e.refreshToken(ctx, sess)
		if err == nil {
			e.PersistLogin(resp)
		}
		return resp, err
	case "POST /login/logout":
		e.Logout()
		return map[string]interface{}{"status": 1}, nil
	case "GET /login/qr/key":
		return e.getQRKey(ctx, sess)
	case "GET /login/qr/check":
		resp, err := e.checkQRStatus(ctx, sess, params["key"])
		if err == nil {
			e.PersistLogin(resp)
		}
		return resp, err
	case "GET /login/wx/create":
		return e.wxQRCreate(ctx)
	case "GET /login/wx/check":
		return e.wxQRCheck(ctx, params["uuid"])
	case "POST /login/openplat":
		resp, err := e.loginByOpenplat(ctx, sess, params["code"])
		if err == nil {
			e.PersistLogin(resp)
		}
		return resp, err

	// ---- Search ----
	case "GET /search":
		kw := firstNonEmpty(params["keywords"], params["keyword"])
		page := parseInt64Default(params["page"], 1)
		ps := parseInt64Default(params["pagesize"], 30)
		st := firstNonEmpty(params["type"], "song")
		return e.searchRaw(ctx, sess, kw, page, ps, st)
	case "GET /search/hot":
		return e.searchHot(ctx, sess)
	case "GET /search/suggest":
		kw := firstNonEmpty(params["keywords"], params["keyword"])
		return e.searchSuggest(ctx, sess, kw)

	// ---- Song & Climax ----
	case "GET /song/url":
		freePart := params["free_part"] == "1" || params["free_part"] == "true"
		return e.getPlayURL(ctx, sess, params["hash"], params["quality"], params["album_id"], params["album_audio_id"], freePart)
	case "GET /song/climax":
		return e.getSongClimax(ctx, sess, params["hash"])

	// ---- MV / Video ----
	case "GET /video/url":
		return e.videoURL(ctx, sess, params["hash"])
	case "GET /video/detail":
		return e.videoDetail(ctx, sess, firstNonEmpty(params["id"], params["ids"]))
	case "GET /kmr/audio/mv":
		return e.kmrAudioMV(ctx, sess, firstNonEmpty(params["album_audio_id"], params["ids"]), firstNonEmpty(params["fields"], "h264,h265"))
	case "GET /scene/video/list":
		return e.sceneVideos(ctx, sess, params["tag_id"], parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30))

	// ---- Lyrics ----
	case "GET /search/lyric":
		return e.searchLyric(ctx, sess, params["hash"], params["album_audio_id"], params["keyword"], params["man"])
	case "GET /lyric":
		dec := params["decode"] != "0" && params["decode"] != "false"
		return e.getLyric(ctx, sess, params["id"], params["accesskey"], firstNonEmpty(params["fmt"], "krc"), dec)

	// ---- User & Cloud ----
	case "GET /user/detail":
		return e.userDetail(ctx, sess)
	case "GET /user/playlist":
		return e.userPlaylist(ctx, sess, parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 50))
	case "GET /user/cloud":
		return e.userCloud(ctx, sess, parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30))
	case "GET /user/cloud/url":
		return e.userCloudURL(ctx, sess, params["hash"], params["album_audio_id"], params["audio_id"], params["name"])
	case "GET /user/vip/detail":
		return e.userVipDetail(ctx, sess)

	// ---- Discover & FM ----
	case "GET /top/playlist":
		return e.recommendPlaylists(ctx, sess, parseInt64Default(params["category_id"], 0), parseInt64Default(params["page"], 1))
	case "GET /top/song":
		rid := parseInt64Default(firstNonEmpty(params["type"], params["rank_id"]), 21608)
		return e.newSongs(ctx, sess, rid, parseInt64Default(params["page"], 1))
	case "GET /top/album":
		return e.topAlbum(ctx, sess, parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30))
	case "GET /recommend/songs":
		return e.recommendSongs(ctx, sess)
	case "GET /ai/recommend":
		return e.aiRecommend(ctx, sess, params["album_audio_ids"])
	case "GET /personal/fm":
		var playtime *int64
		if params["playtime"] != "" {
			if pt, err := strconv.ParseInt(params["playtime"], 10, 64); err == nil {
				playtime = &pt
			}
		}
		overplay := params["is_overplay"] == "1" || params["is_overplay"] == "true"
		return e.personalFM(ctx, sess, params["hash"], params["songid"], playtime,
			firstNonEmpty(params["action"], "play"),
			firstNonEmpty(params["mode"], "normal"),
			parseInt64Default(params["song_pool_id"], 0),
			overplay,
			parseInt64Default(params["remain_song_cnt"], 0))

	// ---- Rank ----
	case "GET /rank/list":
		return e.rankList(ctx, sess, parseInt64Default(params["withsong"], 1))
	case "GET /rank/info":
		return e.rankInfo(ctx, sess, parseInt64Default(params["rankid"], 0), parseInt64Default(params["rank_cid"], 0), parseInt64Default(params["album_img"], 1), params["zone"])
	case "GET /rank/audio":
		return e.rankAudio(ctx, sess, parseInt64Default(params["rankid"], 0), parseInt64Default(params["rank_cid"], 0), parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30))
	case "GET /rank/top":
		return e.rankTop(ctx, sess)

	// ---- Album ----
	case "GET /album/shop":
		return e.albumShop(ctx, sess)
	case "GET /album/detail":
		return e.albumDetail(ctx, sess, firstNonEmpty(params["album_id"], params["id"]))
	case "GET /album/songs":
		return e.albumSongs(ctx, sess, firstNonEmpty(params["album_id"], params["id"]), parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30))

	// ---- FM ----
	case "GET /fm/recommend":
		return e.fmRecommend(ctx, sess)
	case "GET /fm/songs":
		return e.fmSongs(ctx, sess, firstNonEmpty(params["fmid"], params["fm_ids"]), parseInt64Default(firstNonEmpty(params["type"], params["fmtype"]), 2), parseInt64Default(params["offset"], 0), parseInt64Default(params["size"], 30))
	case "GET /fm/class":
		return e.fmClass(ctx, sess)
	case "GET /fm/image":
		return e.fmImage(ctx, sess, firstNonEmpty(params["fmid"], params["fm_ids"]))

	// ---- Playlist ----
	case "GET /playlist/similar":
		return e.playlistSimilar(ctx, sess, params["ids"])
	case "GET /playlist/detail":
		return e.playlistInfo(ctx, sess, firstNonEmpty(params["ids"], params["id"]))
	case "GET /playlist/track/all":
		ps := parseInt64Default(params["pagesize"], 30)
		beginIdx := int64(0)
		if params["begin_idx"] != "" {
			beginIdx = parseInt64Default(params["begin_idx"], 0)
		} else if params["page"] != "" {
			p := parseInt64Default(params["page"], 1)
			if p < 1 {
				p = 1
			}
			beginIdx = (p - 1) * ps
		}
		return e.playlistTracks(ctx, sess, params["id"], beginIdx, ps)
	case "POST /playlist/external/parse":
		src := firstNonEmpty(params["sourceText"], params["SourceText"], params["source_text"])
		return e.ParseExternalPlaylist(ctx, src), nil
	case "POST /playlist/create":
		name := firstNonEmpty(params["name"], "新歌单")
		isPri := parseInt64Default(firstNonEmpty(params["is_pri"], params["type"]), 0)
		return e.createPlaylist(ctx, sess, name, isPri)
	case "POST /playlist/add":
		return e.collectPlaylist(ctx, sess, params["name"], firstNonEmpty(params["list_create_gid"], params["global_collection_id"]))
	case "POST /playlist/del":
		return e.deletePlaylist(ctx, sess, firstNonEmpty(params["listid"], params["listId"]))
	case "POST /playlist/tracks/add":
		listid := firstNonEmpty(params["listId"], params["listid"])
		songs := parseAddSongs(body["songs"])
		return e.addTracks(ctx, sess, listid, songs)
	case "POST /playlist/tracks/del":
		listid := firstNonEmpty(params["listid"], params["listId"])
		fileIDs := parseFileIDs(body, params)
		return e.removeTracks(ctx, sess, listid, fileIDs)

	// ---- Artist ----
	case "GET /artist/detail":
		return e.artistDetail(ctx, sess, params["id"])
	case "GET /artist/audios":
		return e.artistAudios(ctx, sess, params["id"], parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30), firstNonEmpty(params["sort"], "hot"))
	case "GET /artist/albums":
		return e.artistAlbums(ctx, sess, params["id"], parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30), firstNonEmpty(params["sort"], "new"))
	case "GET /artist/videos":
		return e.artistVideos(ctx, sess, params["id"], parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 30), firstNonEmpty(params["tag"], "all"))

	// ---- Comment ----
	case "GET /comment/music":
		return e.musicComments(ctx, sess, params["mixsongid"], parseInt64Default(params["page"], 1), parseInt64Default(params["pagesize"], 20), parseInt64Default(params["show_classify"], 1), parseInt64Default(params["show_hotword_list"], 1))

	// ---- Youth VIP & Report ----
	case "GET /youth/month/vip/record":
		return e.monthVipRecord(ctx, sess)
	case "GET /youth/day/vip":
		return e.receiveOneDayVip(ctx, sess)
	case "GET /youth/day/vip/upgrade":
		return e.upgradeVip(ctx, sess)
	case "POST /listen/timeadd":
		return e.listenTimeAdd(ctx, sess)

	default:
		return nil, fmt.Errorf("unknown route: %s %s", method, path)
	}
}

func requireLogin(s kugou.Session) error {
	if !s.IsLoggedIn() {
		return errors.New("此操作需要先登录账号")
	}
	return nil
}

func asString(v interface{}) string {
	switch x := v.(type) {
	case string:
		return x
	case float64:
		return strconv.FormatInt(int64(x), 10)
	case int64:
		return strconv.FormatInt(x, 10)
	case int:
		return strconv.Itoa(x)
	case json.Number:
		return x.String()
	default:
		return ""
	}
}

func asInt64(v interface{}) (int64, bool) {
	switch x := v.(type) {
	case float64:
		return int64(x), true
	case int64:
		return x, true
	case int:
		return int64(x), true
	case string:
		i, err := strconv.ParseInt(strings.TrimSpace(x), 10, 64)
		return i, err == nil
	default:
		return 0, false
	}
}

func parseInt64Default(s string, def int64) int64 {
	if s == "" {
		return def
	}
	v, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
	if err != nil {
		return def
	}
	return v
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}
