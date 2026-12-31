package services

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"ecellsmusic/internal/kugou"
)

const (
	fakeMPersonal = "ca981cfc583a4c37f28d2d49000013c16a0a"
	identifyUA    = "KuGou/11490 (Android)"
)

var magicQualities = map[string]bool{
	"piano": true, "acappella": true, "subwoofer": true,
	"ancient": true, "dj": true, "surnay": true,
}

func normalizeQuality(q string) string {
	if magicQualities[q] {
		return "magic_" + q
	}
	if q != "" {
		return q
	}
	return "128"
}

// ---- Song & Climax ----

func (e *Engine) getPlayURL(ctx context.Context, sess kugou.Session, hash, quality, albumID, albumAudioID string, freePart bool) (interface{}, error) {
	dfid := sess.DFID
	if strings.TrimSpace(dfid) == "" || dfid == "-" {
		dfid = kugou.RandomString(24)
	}
	fp := "0"
	if freePart {
		fp = "1"
	}
	req := kugou.NewGet("/v5/url").
		Param("album_id", firstNonEmpty(albumID, "0")).
		Param("area_code", "1").
		Param("hash", strings.ToLower(hash)).
		Param("ssa_flag", "is_fromtrack").
		Param("version", "11430").
		Param("page_id", "967177915").
		Param("quality", normalizeQuality(quality)).
		Param("album_audio_id", firstNonEmpty(albumAudioID, "0")).
		Param("behavior", "play").
		Param("pid", "411").
		Param("cmd", "26").
		Param("pidversion", "3001").
		Param("IsFreePart", fp).
		Param("ppage_id", "356753938,823673182,967485191").
		Param("cdnBackup", "1").
		Param("module", "").
		Param("clientver", "11430").
		Router("trackercdn.kugou.com").
		Sig(kugou.SigV5)
	req.SpecificDFID = dfid
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) getSongClimax(ctx context.Context, sess kugou.Session, hash string) (interface{}, error) {
	var data []map[string]string
	for _, h := range strings.Split(hash, ",") {
		h = strings.TrimSpace(h)
		if h != "" {
			data = append(data, map[string]string{"hash": h})
		}
	}
	b, _ := json.Marshal(data)
	req := kugou.NewGet("/v1/audio_climax/audio").
		Base("https://expendablekmrcdn.kugou.com").
		Param("data", string(b))
	return kugou.Send(ctx, e.client, sess, req)
}

// ---- Search ----

func (e *Engine) searchRaw(ctx context.Context, sess kugou.Session, keyword string, page, pagesize int64, searchType string) (interface{}, error) {
	prefix := "v1"
	if searchType == "song" {
		prefix = "v3"
	}
	req := kugou.NewGet(fmt.Sprintf("/%s/search/%s", prefix, searchType)).
		Param("keyword", keyword).
		Param("page", strconv.FormatInt(page, 10)).
		Param("pagesize", strconv.FormatInt(pagesize, 10)).
		Param("platform", "AndroidFilter").
		Param("iscorrection", "1").
		Router("complexsearch.kugou.com")
	if searchType != "song" && searchType != "album" {
		req.Param("albumhide", "0").Param("nocollect", "0")
	}
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) searchHot(ctx context.Context, sess kugou.Session) (interface{}, error) {
	req := kugou.NewGet("/api/v3/search/hot_tab").
		Param("navid", "1").
		Param("plat", "2").
		Router("msearch.kugou.com")
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) searchSuggest(ctx context.Context, sess kugou.Session, keyword string) (interface{}, error) {
	req := kugou.NewGet("/v2/getSearchTip").
		Param("keyword", keyword).
		Param("AlbumTipCount", "0").
		Param("CorrectTipCount", "0").
		Param("MVTipCount", "0").
		Param("MusicTipCount", "10").
		Param("radiotip", "1").
		Router("searchtip.kugou.com")
	return kugou.Send(ctx, e.client, sess, req)
}

// ---- Discover ----

func (e *Engine) recommendPlaylists(ctx context.Context, sess kugou.Session, categoryID, page int64) (interface{}, error) {
	ct := time.Now().Unix()
	dfid := firstNonEmpty(sess.DFID, "-")
	body := map[string]interface{}{
		"appid":               kugou.AppID,
		"mid":                 kugou.MD5Str(dfid),
		"clientver":           kugou.ClientVer,
		"platform":            "android",
		"clienttime":          ct,
		"userid":              sess.UserID,
		"module_id":           1,
		"page":                page,
		"pagesize":            30,
		"key":                 kugou.CalcLoginKey(ct),
		"req_multi":           1,
		"retrun_min":          5,
		"return_special_falg": 1,
		"special_recommend": map[string]interface{}{
			"withtag": 1, "withsong": 0, "sort": 1, "ugc": 1, "is_selected": 0,
			"withrecommend": 1, "area_code": 1, "categoryid": categoryID,
		},
	}
	req := kugou.NewPost("/v2/special_recommend").Router("specialrec.service.kugou.com").Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) newSongs(ctx context.Context, sess kugou.Session, rankID, page int64) (interface{}, error) {
	body := map[string]interface{}{
		"rank_id": rankID, "userid": sess.UserID, "page": page, "pagesize": 30, "tags": []interface{}{},
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/musicadservice/container/v1/newsong_publish").Body(body))
}

func (e *Engine) recommendSongs(ctx context.Context, sess kugou.Session) (interface{}, error) {
	body := map[string]interface{}{"platform": "android", "userid": sess.UserID}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/everyday_song_recommend").Router("everydayrec.service.kugou.com").Body(body))
}

func (e *Engine) aiRecommend(ctx context.Context, sess kugou.Session, albumAudioIDs string) (interface{}, error) {
	nowMs := time.Now().UnixMilli()
	var recSource []map[string]int64
	for _, s := range strings.Split(albumAudioIDs, ",") {
		if n, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64); err == nil {
			recSource = append(recSource, map[string]int64{"ID": n})
		}
	}
	body := map[string]interface{}{
		"platform": "ios", "clientver": kugou.ClientVer, "clienttime": nowMs,
		"userid": sess.UserID, "client_playlist": []interface{}{}, "source_type": 2, "playlist_ver": 2,
		"area_code": 1, "appid": kugou.AppID, "key": kugou.CalcLoginKey(nowMs),
		"mid": firstNonEmpty(sess.Mid, "-"), "recommend_source": recSource,
	}
	req := kugou.NewPost("/recommend").Router("songlistairec.kugou.com").Body(body)
	req.ClearDefaultParams = true
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) topAlbum(ctx context.Context, sess kugou.Session, page, pagesize int64) (interface{}, error) {
	body := map[string]interface{}{
		"apiver": 20, "token": sess.Token, "page": page, "pagesize": pagesize, "withpriv": 1,
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/musicadservice/v1/mobile_newalbum_sp").Body(body))
}

func (e *Engine) personalFM(ctx context.Context, sess kugou.Session, hash, songid string, playtime *int64, action, mode string, songPoolID int64, isOverplay bool, remainCnt int64) (interface{}, error) {
	nowMs := time.Now().UnixMilli()
	ov := 0
	if isOverplay {
		ov = 1
	}
	body := map[string]interface{}{
		"appid": kugou.AppID, "clienttime": nowMs, "mid": firstNonEmpty(sess.Mid, "-"),
		"action": action, "recommend_source_locked": 0, "song_pool_id": songPoolID,
		"callerid": 0, "m_type": 1, "platform": "android", "area_code": 1,
		"remain_songcnt": remainCnt, "clientver": kugou.ClientVer, "is_overplay": ov,
		"mode": mode, "fakem": fakeMPersonal, "key": kugou.CalcLoginKey(nowMs),
	}
	if sess.UserID != "" && sess.UserID != "0" {
		uid, _ := strconv.ParseInt(sess.UserID, 10, 64)
		body["userid"] = uid
		body["kguid"] = uid
	}
	if sess.Token != "" {
		body["token"] = sess.Token
	}
	if sess.VipType != "" {
		vt, _ := strconv.ParseInt(sess.VipType, 10, 64)
		body["vip_type"] = vt
	}
	if hash != "" {
		body["hash"] = hash
	}
	if songid != "" {
		body["songid"] = songid
	}
	if playtime != nil {
		body["playtime"] = *playtime
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/v2/personal_recommend").Router("persnfm.service.kugou.com").Body(body))
}

// ---- Rank ----

func (e *Engine) rankList(ctx context.Context, sess kugou.Session, withSong int64) (interface{}, error) {
	req := kugou.NewGet("/ocean/v6/rank/list").
		Param("plat", "2").
		Param("withsong", strconv.FormatInt(withSong, 10)).
		Param("parentid", "0")
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) rankInfo(ctx context.Context, sess kugou.Session, rankid, rankCID, albumImg int64, zone string) (interface{}, error) {
	req := kugou.NewGet("/ocean/v6/rank/info").
		Param("rank_cid", strconv.FormatInt(rankCID, 10)).
		Param("rankid", strconv.FormatInt(rankid, 10)).
		Param("with_album_img", strconv.FormatInt(albumImg, 10)).
		Param("zone", zone)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) rankAudio(ctx context.Context, sess kugou.Session, rankid, rankCID, page, pagesize int64) (interface{}, error) {
	body := map[string]interface{}{
		"show_portrait_mv": 1, "show_type_total": 1, "filter_original_remarks": 1,
		"area_code": 1, "pagesize": pagesize, "rank_cid": rankCID, "type": 1,
		"page": page, "rank_id": rankid,
	}
	req := kugou.NewPost("/openapi/kmr/v2/rank/audio").Header("kg-tid", "369").Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) rankTop(ctx context.Context, sess kugou.Session) (interface{}, error) {
	return kugou.Send(ctx, e.client, sess, kugou.NewGet("/mobileservice/api/v5/rank/rec_rank_list"))
}

// ---- Album ----

func (e *Engine) albumShop(ctx context.Context, sess kugou.Session) (interface{}, error) {
	return kugou.Send(ctx, e.client, sess, kugou.NewGet("/zhuanjidata/v3/album_shop_v2/get_classify_data"))
}

func (e *Engine) albumDetail(ctx context.Context, sess kugou.Session, albumID string) (interface{}, error) {
	body := map[string]interface{}{
		"data":   []map[string]string{{"album_id": albumID}},
		"is_buy": 0,
		"fields": "album_id,album_name,publish_date,sizable_cover,intro,language,is_publish,heat,type,quality,authors,exclusive,author_name,trans_param",
	}
	req := kugou.NewPost("/kmr/v2/albums").Router("openapi.kugou.com").Header("kg-tid", "255").Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) albumSongs(ctx context.Context, sess kugou.Session, albumID string, page, pagesize int64) (interface{}, error) {
	body := map[string]interface{}{
		"album_id": albumID, "is_buy": 0, "page": page, "pagesize": pagesize,
	}
	req := kugou.NewPost("/v1/album_audio/lite").Router("openapi.kugou.com").Header("kg-tid", "255").Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

// ---- FM ----

func fmSignedBody(sess kugou.Session, nowMs int64, body map[string]interface{}) map[string]interface{} {
	body["appid"] = kugou.OfficialAppID
	body["clienttime"] = nowMs
	body["clientver"] = kugou.OfficialClientVer
	body["key"] = kugou.CalcOfficialKey(nowMs)
	body["mid"] = kugou.CalcNewMid(sess.DFID)
	return body
}

func (e *Engine) fmRecommend(ctx context.Context, sess kugou.Session) (interface{}, error) {
	body := fmSignedBody(sess, time.Now().UnixMilli(), map[string]interface{}{
		"rcmdsongcount": 1, "level": 0, "area_code": 1, "get_tracker": 1, "uid": 0,
	})
	req := kugou.NewPost("/v1/rcmd_list").Router("fm.service.kugou.com").Sig(kugou.SigOfficialAndroid).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) fmSongs(ctx context.Context, sess kugou.Session, fmIDs string, fmType, offset, size int64) (interface{}, error) {
	var data []map[string]interface{}
	for _, id := range strings.Split(fmIDs, ",") {
		id = strings.TrimSpace(id)
		if id != "" {
			data = append(data, map[string]interface{}{
				"fmid": id, "fmtype": fmType, "offset": offset, "size": size, "singername": "",
			})
		}
	}
	body := fmSignedBody(sess, time.Now().UnixMilli(), map[string]interface{}{
		"area_code": 1, "data": data, "get_tracker": 1, "uid": sess.UserID,
	})
	req := kugou.NewPost("/v1/app_song_list_offset").Router("fm.service.kugou.com").Sig(kugou.SigOfficialAndroid).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) fmClass(ctx context.Context, sess kugou.Session) (interface{}, error) {
	body := fmSignedBody(sess, time.Now().UnixMilli(), map[string]interface{}{
		"kguid": sess.UserID, "platform": "android", "uid": sess.UserID, "get_tracker": 1,
	})
	req := kugou.NewPost("/v1/class_fm_song").Router("fm.service.kugou.com").Sig(kugou.SigOfficialAndroid).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) fmImage(ctx context.Context, sess kugou.Session, fmIDs string) (interface{}, error) {
	var data []map[string]interface{}
	for _, id := range strings.Split(fmIDs, ",") {
		id = strings.TrimSpace(id)
		if id != "" {
			data = append(data, map[string]interface{}{
				"fields": "imgUrl100,imgUrl50", "fmid": id, "fmtype": 2,
			})
		}
	}
	body := fmSignedBody(sess, time.Now().UnixMilli(), map[string]interface{}{
		"data": data, "dfid": sess.DFID,
	})
	req := kugou.NewPost("/v1/fm_info").Router("fm.service.kugou.com").Sig(kugou.SigOfficialAndroid).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

// ---- Artist ----

func (e *Engine) artistDetail(ctx context.Context, sess kugou.Session, id string) (interface{}, error) {
	req := kugou.NewPost("/kmr/v3/author").Router("openapi.kugou.com").Header("kg-tid", "36").Body(map[string]interface{}{"author_id": id})
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) artistAudios(ctx context.Context, sess kugou.Session, id string, page, pagesize int64, sortMode string) (interface{}, error) {
	s := 2
	if sortMode == "hot" {
		s = 1
	}
	body := map[string]interface{}{
		"appid": kugou.AppID, "clientver": kugou.ClientVer, "mid": kugou.CalcNewMid(sess.DFID),
		"clienttime": time.Now().Unix(), "key": kugou.CalcLoginKey(time.Now().UnixMilli()),
		"author_id": id, "pagesize": pagesize, "page": page, "sort": s, "area_code": "all",
	}
	req := kugou.NewPost("/kmr/v1/audio_group/author").Base("https://openapi.kugou.com").Router("openapi.kugou.com").Header("kg-tid", "220").Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) artistAlbums(ctx context.Context, sess kugou.Session, id string, page, pagesize int64, sortMode string) (interface{}, error) {
	s := 1
	if sortMode == "hot" {
		s = 3
	}
	body := map[string]interface{}{
		"author_id": id, "pagesize": pagesize, "page": page, "sort": s, "category": 1, "area_code": "all",
	}
	req := kugou.NewPost("/kmr/v1/author/albums").Router("openapi.kugou.com").Header("kg-tid", "36").Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) artistVideos(ctx context.Context, sess kugou.Session, id string, page, pagesize int64, tag string) (interface{}, error) {
	tagIdx := ""
	switch tag {
	case "official":
		tagIdx = "18"
	case "live":
		tagIdx = "20"
	case "fan":
		tagIdx = "23"
	case "artist":
		tagIdx = "42419"
	}
	req := kugou.NewGet("/kmr/v1/author/videos").
		Base("https://openapicdn.kugou.com").
		Param("author_id", id).
		Param("is_fanmade", "").
		Param("tag_idx", tagIdx).
		Param("pagesize", strconv.FormatInt(pagesize, 10)).
		Param("page", strconv.FormatInt(page, 10))
	return kugou.Send(ctx, e.client, sess, req)
}

// ---- MV / Video ----

func (e *Engine) videoURL(ctx context.Context, sess kugou.Session, hash string) (interface{}, error) {
	dfid := sess.DFID
	if strings.TrimSpace(dfid) == "" || dfid == "-" {
		dfid = kugou.RandomString(24)
	}
	req := kugou.NewGet("/v2/interface/index").
		Param("backupdomain", "1").
		Param("cmd", "123").
		Param("ext", "mp4").
		Param("ismp3", "0").
		Param("hash", strings.ToLower(hash)).
		Param("pid", "1").
		Param("type", "1").
		Router("trackermv.kugou.com").
		Sig(kugou.SigV5)
	req.SpecificDFID = dfid
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) videoDetail(ctx context.Context, sess kugou.Session, ids string) (interface{}, error) {
	now := time.Now().Unix()
	mid := kugou.CalcNewMid(sess.DFID)
	var data []map[string]string
	for _, id := range strings.Split(ids, ",") {
		id = strings.TrimSpace(id)
		if id != "" {
			data = append(data, map[string]string{"video_id": id})
		}
	}
	body := map[string]interface{}{
		"appid": kugou.AppID, "clientver": kugou.ClientVer, "clienttime": now,
		"mid": mid, "uuid": kugou.MD5Str(sess.DFID + mid), "dfid": sess.DFID,
		"token": sess.Token, "key": kugou.CalcLoginKey(now), "show_resolution": 1, "data": data,
	}
	req := kugou.NewPost("/v1/video").Router("kmr.service.kugou.com").Body(body)
	req.ClearDefaultParams = true
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) kmrAudioMV(ctx context.Context, sess kugou.Session, ids, fields string) (interface{}, error) {
	var data []map[string]string
	for _, id := range strings.Split(ids, ",") {
		id = strings.TrimSpace(id)
		if id != "" {
			data = append(data, map[string]string{"album_audio_id": id})
		}
	}
	req := kugou.NewPost("/kmr/v1/audio/mv").Router("openapi.kugou.com").Header("kg-tid", "38").Body(map[string]interface{}{
		"data": data, "fields": fields,
	})
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) sceneVideos(ctx context.Context, sess kugou.Session, tagID string, page, pagesize int64) (interface{}, error) {
	body := map[string]interface{}{
		"appid": kugou.AppID, "clientver": kugou.ClientVer, "token": sess.Token,
		"userid": sess.UserID, "tag_id": tagID, "page": page, "page_size": pagesize, "exposed_data": []interface{}{},
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/scene/v1/distribution/video_list").Body(body))
}

// ---- Comment ----

func (e *Engine) musicComments(ctx context.Context, sess kugou.Session, mixsongid string, page, pagesize, showClassify, showHotword int64) (interface{}, error) {
	req := kugou.NewPost("/mcomment/v1/cmtlist").
		Param("appid", kugou.OfficialAppID).
		Param("clientver", kugou.OfficialClientVer).
		Param("mixsongid", mixsongid).
		Param("need_show_image", "1").
		Param("p", strconv.FormatInt(page, 10)).
		Param("pagesize", strconv.FormatInt(pagesize, 10)).
		Param("show_classify", strconv.FormatInt(showClassify, 10)).
		Param("show_hotword_list", strconv.FormatInt(showHotword, 10)).
		Param("extdata", "0").
		Param("code", kugou.CommentSongCode).
		Sig(kugou.SigOfficialAndroid)
	return kugou.Send(ctx, e.client, sess, req)
}

// ---- User, Cloud & VIP ----

func (e *Engine) userDetail(ctx context.Context, sess kugou.Session) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	ct := time.Now().Unix()
	pkBytes, _ := json.Marshal(map[string]interface{}{"token": sess.Token, "clienttime": ct})
	pk := strings.ToUpper(kugou.RSAEncryptNoPadding(string(pkBytes), true))
	uid, _ := strconv.ParseInt(sess.UserID, 10, 64)
	body := map[string]interface{}{"visit_time": ct, "usertype": 1, "p": pk, "userid": uid}
	req := kugou.NewPost("/v3/get_my_info").Base(kugou.DefaultGateway).Router("usercenter.kugou.com").
		Param("plat", "1").Param("clienttime", strconv.FormatInt(ct, 10)).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) userVipDetail(ctx context.Context, sess kugou.Session) (interface{}, error) {
	req := kugou.NewGet("/v1/get_union_vip").Base("https://kugouvip.kugou.com").Param("busi_type", "concept")
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) userPlaylist(ctx context.Context, sess kugou.Session, page, pagesize int64) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	body := map[string]interface{}{
		"userid": sess.UserID, "token": sess.Token, "total_ver": 979,
		"type": 2, "page": page, "pagesize": pagesize,
	}
	req := kugou.NewPost("/v7/get_all_list").Router("cloudlist.service.kugou.com").
		Param("plat", "1").Param("userid", sess.UserID).Param("token", sess.Token).Body(body)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) userCloud(ctx context.Context, sess kugou.Session, page, pagesize int64) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	ct := time.Now().Unix()
	bodyBytes, _ := json.Marshal(map[string]interface{}{"page": page, "pagesize": pagesize, "getkmr": 1})
	aesRes := kugou.PlaylistAESEncrypt(string(bodyBytes))
	pBytes, _ := json.Marshal(map[string]interface{}{"aes": aesRes.TempKey, "uid": sess.UserID, "token": sess.Token})
	p := strings.ToUpper(kugou.RSAEncryptPKCS1(string(pBytes), true))
	bin, err := base64.StdEncoding.DecodeString(aesRes.CipherText)
	if err != nil {
		return nil, err
	}

	req := kugou.NewPost("/v1/get_list").
		Base("https://mcloudservice.kugou.com").
		Param("clienttime", strconv.FormatInt(ct, 10)).
		Param("mid", sess.Mid).
		Param("key", kugou.CalcLoginKey(ct)).
		Param("clientver", kugou.ClientVer).
		Param("appid", kugou.AppID).
		Param("p", p).
		WithBinaryBody(bin)
	req.ClearDefaultParams = true
	req.NotSignature = true

	resp, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	if m, ok := resp.(map[string]interface{}); ok {
		if raw := asString(m["__raw_base64__"]); raw != "" {
			if decStr, derr := kugou.PlaylistAESDecrypt(raw, aesRes.TempKey); derr == nil {
				var decVal interface{}
				if json.Unmarshal([]byte(decStr), &decVal) == nil {
					return decVal, nil
				}
			}
		}
	}
	return resp, nil
}

func (e *Engine) userCloudURL(ctx context.Context, sess kugou.Session, hash, albumAudioID, audioID, name string) (interface{}, error) {
	h := strings.ToLower(hash)
	const pid int64 = 20026
	req := kugou.NewGet("/bsstrackercdngz/v2/query_musicclound_url").
		Param("hash", h).
		Param("ssa_flag", "is_fromtrack").
		Param("version", "20102").
		Param("ssl", "0").
		Param("album_audio_id", firstNonEmpty(albumAudioID, "0")).
		Param("pid", strconv.FormatInt(pid, 10)).
		Param("audio_id", firstNonEmpty(audioID, "0")).
		Param("kv_id", "2").
		Param("key", kugou.CalcCloudKey(h, pid)).
		Param("bucket", "musicclound").
		Param("name", name).
		Param("with_res_tag", "0")
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) receiveOneDayVip(ctx context.Context, sess kugou.Session) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	req := kugou.NewPost("/youth/v1/recharge/receive_vip_listen_song").
		Param("source_id", "90139").
		Param("receive_day", time.Now().Format("2006-01-02"))
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) upgradeVip(ctx context.Context, sess kugou.Session) (interface{}, error) {
	if err := requireLogin(sess); err != nil {
		return nil, err
	}
	req := kugou.NewPost("/youth/v1/listen_song/upgrade_vip_reward").
		Param("kugouid", sess.UserID).
		Param("ad_type", "1")
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) monthVipRecord(ctx context.Context, sess kugou.Session) (interface{}, error) {
	return kugou.Send(ctx, e.client, sess, kugou.NewGet("/youth/v1/activity/get_month_vip_record").Param("latest_limit", "100"))
}

func (e *Engine) listenTimeAdd(ctx context.Context, sess kugou.Session) (interface{}, error) {
	ct := time.Now().Unix()
	pBytes, _ := json.Marshal(map[string]interface{}{"token": sess.Token, "clienttime_ms": ct})
	p := strings.ToUpper(kugou.RSAEncryptNoPadding(string(pBytes), true))
	body := map[string]interface{}{
		"p": p, "appid": kugou.AppID, "mid": sess.Mid, "clientver": kugou.ClientVer,
		"clienttime": ct, "type": "1", "uuid": "", "userid": sess.UserID, "key": kugou.CalcLoginKey(ct),
	}
	return kugou.Send(ctx, e.client, sess, kugou.NewPost("/v2/get_grade_info").Base("http://userinfo.user.kugou.com").Body(body))
}

// ---- Audio Fingerprint Identify ----

type IdentifyCandidate struct {
	Name         string  `json:"name"`
	Singer       string  `json:"singer"`
	Hash         string  `json:"hash"`
	AlbumAudioID string  `json:"album_audio_id"`
	AlbumID      string  `json:"album_id"`
	AlbumName    string  `json:"album_name"`
	Cover        string  `json:"cover"`
	DurationMs   int64   `json:"duration_ms"`
	Dist         float64 `json:"dist"`
	Hash320      string  `json:"hash_320"`
	HashFlac     string  `json:"hash_flac"`
}

func (e *Engine) IdentifyMusic(ctx context.Context, pcm []byte) ([]IdentifyCandidate, error) {
	sess := e.SessionSnapshot()
	uid := firstNonEmpty(sess.UserID, "0")
	req := kugou.NewPost("/fingerprint.service/v1/music_trackid_mulit").
		Param("fpid", strconv.FormatInt(time.Now().UnixMilli(), 10)).
		Param("area_code", "1").
		Param("include_unpublish", "1").
		Param("useid", uid).
		Param("multi_result", "1").
		Header("User-Agent", identifyUA).
		WithBinaryBody(pcm)
	req.ContentType = "application/octet-stream"

	resp, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	return ParseIdentifyCandidates(resp), nil
}

func ParseIdentifyCandidates(v interface{}) []IdentifyCandidate {
	var list []interface{}
	switch x := v.(type) {
	case []interface{}:
		list = x
	case map[string]interface{}:
		if arr, ok := x["data"].([]interface{}); ok {
			list = arr
		}
	}
	if len(list) == 0 {
		return nil
	}

	getField := func(m map[string]interface{}, keys ...string) string {
		for _, k := range keys {
			if s := asString(m[k]); s != "" {
				return s
			}
		}
		return ""
	}

	out := make([]IdentifyCandidate, 0, len(list))
	for _, raw := range list {
		item, ok := raw.(map[string]interface{})
		if !ok {
			continue
		}
		hash := getField(item, "hash", "hash_128", "FileHash")
		if hash == "" {
			continue
		}
		dist := 1.0
		switch dv := item["dist"].(type) {
		case float64:
			dist = dv
		case string:
			if f, err := strconv.ParseFloat(dv, 64); err == nil {
				dist = f
			}
		}
		if dist < 0 {
			dist = 0
		} else if dist > 1 {
			dist = 1
		}
		albumName := getField(item, "albumname", "album_name")
		if albumName == "" {
			if albums, ok := item["album"].([]interface{}); ok && len(albums) > 0 {
				if a0, ok := albums[0].(map[string]interface{}); ok {
					albumName = getField(a0, "albumname", "album_name")
				}
			}
		}
		var dur int64
		for _, dk := range []string{"timelength", "timelength_128", "duration"} {
			if n, ok := asInt64(item[dk]); ok && n > 0 {
				dur = n
				break
			}
		}
		out = append(out, IdentifyCandidate{
			Name:         getField(item, "songname", "song_name", "filename", "name"),
			Singer:       getField(item, "singername", "singer_name", "author_name"),
			Hash:         hash,
			AlbumAudioID: getField(item, "album_audio_id", "mixsongid", "audio_id"),
			AlbumID:      getField(item, "album_id", "albumid"),
			AlbumName:    albumName,
			Cover:        getField(item, "union_cover", "sizable_cover", "cover", "img"),
			DurationMs:   dur,
			Dist:         dist,
			Hash320:      getField(item, "hash_320"),
			HashFlac:     getField(item, "hash_flac"),
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Dist < out[j].Dist })
	return out
}
