package services

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"ecellsmusic/internal/kugou"
)

const (
	liteT1Key   = "5e4ef500e9597fe004bd09a46d8add98"
	liteT1IV    = "04bd09a46d8add98"
	liteT2Key   = "fd14b35e3f81af3817a20ae7adae7020"
	liteT2IV    = "17a20ae7adae7020"
	t2FixedHash = "0f607264fc6318a92b9e13c65db7cd3c"
	liteAppKey  = "c24f74ca2820225badc01946dba4fdf7"
	liteAppIV   = "adc01946dba4fdf7"

	loginAPIHost   = "http://login.user.kugou.com"
	loginRouter    = "login.user.kugou.com"
	loginRetryHost = "https://loginserviceretry.kugou.com"
	loginWebHost   = "https://login-user.kugou.com"

	wxAppID  = "wx72b795aca60ad321"
	wxSecret = "33e486041e5e25729a4e3d2da7502f9a"
)

func tryDecryptSecuParams(resp interface{}, aesKey string) interface{} {
	if aesKey == "" {
		return resp
	}
	m, ok := resp.(map[string]interface{})
	if !ok {
		return resp
	}
	secu := asString(m["secu_params"])
	if secu == "" {
		return resp
	}
	plain, err := kugou.AESDecrypt(secu, aesKey)
	if err != nil {
		return resp
	}
	var dec map[string]interface{}
	if err := json.Unmarshal([]byte(plain), &dec); err != nil {
		return resp
	}
	for k, v := range dec {
		m[k] = v
	}
	return m
}

func (e *Engine) sendSMSCode(ctx context.Context, sess kugou.Session, mobile string) (interface{}, error) {
	req := kugou.NewPost("/v7/send_mobile_code").
		Base(loginAPIHost).
		Router(loginRouter).
		Body(map[string]interface{}{
			"businessid": 5,
			"mobile":     mobile,
			"plat":       3,
		})
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) loginByMobile(ctx context.Context, sess kugou.Session, mobile, code, userid string) (interface{}, error) {
	dateMs := time.Now().UnixMilli()
	t1Enc := kugou.AESEncrypt(fmt.Sprintf("|%d", dateMs), liteT1Key, liteT1IV).CipherText
	t2Raw := fmt.Sprintf("%s|%s|%s|%s|%d", sess.InstallGUID, t2FixedHash, sess.InstallMac, sess.InstallDev, dateMs)
	t2Enc := kugou.AESEncrypt(t2Raw, liteT2Key, liteT2IV).CipherText

	payloadBytes, _ := json.Marshal(map[string]interface{}{"mobile": mobile, "code": code})
	payloadEnc := kugou.AESEncrypt(string(payloadBytes), "", "")

	pkBytes, _ := json.Marshal(map[string]interface{}{"clienttime_ms": dateMs, "key": payloadEnc.TempKey})
	pk := strings.ToUpper(kugou.RSAEncryptNoPadding(string(pkBytes), true))

	masked := mobile
	runes := []rune(mobile)
	if len(runes) > 10 {
		masked = string(runes[:2]) + "*****" + string(runes[10:11])
	}

	body := map[string]interface{}{
		"plat":          1,
		"support_multi": 1,
		"t1":            t1Enc,
		"t2":            t2Enc,
		"clienttime_ms": dateMs,
		"mobile":        masked,
		"key":           kugou.CalcLoginKey(dateMs),
		"pk":            pk,
		"params":        payloadEnc.CipherText,
		"dfid":          "-",
		"dev":           sess.InstallDev,
		"gitversion":    "5f0b7c4",
	}
	loginUID := firstNonEmpty(userid, sess.UserID)
	if loginUID != "" && loginUID != "0" {
		if n, err := strconv.ParseInt(loginUID, 10, 64); err == nil {
			body["userid"] = n
		}
	}

	req := kugou.NewPost("/v7/login_by_verifycode").
		Base(loginRetryHost).
		Router(loginRouter).
		Header("support-calm", "1").
		Body(body)
	resp, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	return tryDecryptSecuParams(resp, payloadEnc.TempKey), nil
}

func (e *Engine) getQRKey(ctx context.Context, sess kugou.Session) (interface{}, error) {
	req := kugou.NewGet("/v2/qrcode").
		Base(loginWebHost).
		Param("appid", "1001").
		Param("clientver", "11040").
		Param("type", "1").
		Param("plat", "4").
		Param("srcappid", "2919").
		Param("qrcode_txt", "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=3116&").
		Sig(kugou.SigWeb)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) checkQRStatus(ctx context.Context, sess kugou.Session, key string) (interface{}, error) {
	req := kugou.NewGet("/v2/get_userinfo_qrcode").
		Base(loginWebHost).
		Param("plat", "4").
		Param("appid", "3116").
		Param("srcappid", "2919").
		Param("qrcode", key).
		Sig(kugou.SigWeb)
	return kugou.Send(ctx, e.client, sess, req)
}

func (e *Engine) refreshToken(ctx context.Context, sess kugou.Session) (interface{}, error) {
	if sess.Token == "" || sess.UserID == "" || sess.UserID == "0" {
		return nil, errors.New("本地无有效 Token，无法刷新")
	}
	dateMs := time.Now().UnixMilli()
	clientTimeSec := dateMs / 1000

	t1Raw := fmt.Sprintf("|%d", dateMs)
	if sess.T1 != "" {
		t1Raw = fmt.Sprintf("%s|%d", sess.T1, dateMs)
	}
	t1Enc := kugou.AESEncrypt(t1Raw, liteT1Key, liteT1IV).CipherText
	t2Raw := fmt.Sprintf("%s|%s|%s|%s|%d", sess.InstallGUID, t2FixedHash, sess.InstallMac, sess.InstallDev, dateMs)
	t2Enc := kugou.AESEncrypt(t2Raw, liteT2Key, liteT2IV).CipherText

	p3Bytes, _ := json.Marshal(map[string]interface{}{"clienttime": clientTimeSec, "token": sess.Token})
	p3Enc := kugou.AESEncrypt(string(p3Bytes), liteAppKey, liteAppIV).CipherText

	paramsEnc := kugou.AESEncrypt("{}", "", "")
	pkBytes, _ := json.Marshal(map[string]interface{}{"clienttime_ms": dateMs, "key": paramsEnc.TempKey})
	pk := strings.ToUpper(kugou.RSAEncryptNoPadding(string(pkBytes), true))

	body := map[string]interface{}{
		"dfid":          "-",
		"p3":            p3Enc,
		"plat":          1,
		"t1":            t1Enc,
		"t2":            t2Enc,
		"t3":            "MCwwLDAsMCwwLDAsMCwwLDA=",
		"pk":            pk,
		"params":        paramsEnc.CipherText,
		"userid":        sess.UserID,
		"clienttime_ms": dateMs,
		"dev":           sess.InstallDev,
	}
	req := kugou.NewPost("/v5/login_by_token").
		Base(loginAPIHost).
		Router(loginRouter).
		Body(body)
	resp, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	return tryDecryptSecuParams(resp, paramsEnc.TempKey), nil
}

func (e *Engine) wxGetJSON(ctx context.Context, rawURL string) (map[string]interface{}, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", rawURL, nil)
	if err != nil {
		return nil, err
	}
	resp, err := e.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	var m map[string]interface{}
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	return m, nil
}

func wxErrJSON(resp map[string]interface{}, prefix string) map[string]interface{} {
	detail := asString(resp["errmsg"])
	if detail == "" {
		b, _ := json.Marshal(resp)
		detail = string(b)
	}
	ec := resp["errcode"]
	if ec == nil {
		ec = -1
	}
	return map[string]interface{}{
		"status":  0,
		"errcode": ec,
		"msg":     fmt.Sprintf("%s: %s", prefix, detail),
	}
}

func (e *Engine) wxQRCreate(ctx context.Context) (interface{}, error) {
	tokenJSON, err := e.wxGetJSON(ctx, fmt.Sprintf(
		"https://api.weixin.qq.com/cgi-bin/token?grant_type=client_credential&appid=%s&secret=%s",
		wxAppID, wxSecret,
	))
	if err != nil {
		return nil, err
	}
	accessToken := asString(tokenJSON["access_token"])
	if accessToken == "" {
		return wxErrJSON(tokenJSON, "微信 access_token 获取失败"), nil
	}

	ticketJSON, err := e.wxGetJSON(ctx, fmt.Sprintf(
		"https://api.weixin.qq.com/cgi-bin/ticket/getticket?type=2&access_token=%s",
		accessToken,
	))
	if err != nil {
		return nil, err
	}
	if ec, ok := asInt64(ticketJSON["errcode"]); !ok || ec != 0 {
		return wxErrJSON(ticketJSON, "微信 sdk_ticket 获取失败"), nil
	}
	ticket := asString(ticketJSON["ticket"])

	ts := time.Now().UnixMilli()
	noncestr := kugou.MD5Str(kugou.RandomString(16))
	signSrc := fmt.Sprintf("appid=%s&noncestr=%s&sdk_ticket=%s&timestamp=%d", wxAppID, noncestr, ticket, ts)
	h := sha1.Sum([]byte(signSrc))
	signature := hex.EncodeToString(h[:])

	connJSON, err := e.wxGetJSON(ctx, fmt.Sprintf(
		"https://open.weixin.qq.com/connect/sdk/qrconnect?appid=%s&noncestr=%s&timestamp=%d&scope=snsapi_userinfo&signature=%s",
		wxAppID, noncestr, ts, signature,
	))
	if err != nil {
		return nil, err
	}
	if ec, ok := asInt64(connJSON["errcode"]); !ok || ec != 0 {
		return wxErrJSON(connJSON, "微信二维码生成失败"), nil
	}
	uuid := asString(connJSON["uuid"])
	if uuid == "" {
		return map[string]interface{}{"status": 0, "errcode": -1, "msg": "微信二维码响应缺少 uuid"}, nil
	}

	qrB64 := ""
	if qm, ok := connJSON["qrcode"].(map[string]interface{}); ok {
		qrB64 = firstNonEmpty(asString(qm["qrcodebase64"]), asString(qm["qrcode"]))
	}
	qrImg := qrB64
	if qrImg != "" && !strings.HasPrefix(qrImg, "data:") {
		qrImg = "data:image/jpeg;base64," + qrImg
	}
	return map[string]interface{}{
		"status":     1,
		"errcode":    0,
		"uuid":       uuid,
		"qrcode_img": qrImg,
		"qrcodeurl":  fmt.Sprintf("https://open.weixin.qq.com/connect/confirm?uuid=%s", uuid),
	}, nil
}

func (e *Engine) wxQRCheck(ctx context.Context, uuid string) (interface{}, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", fmt.Sprintf("https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid=%s", uuid), nil)
	if err != nil {
		return nil, err
	}
	resp, err := e.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	var m map[string]interface{}
	if err := json.Unmarshal(b, &m); err != nil {
		return map[string]interface{}{"wx_errcode": -1, "wx_code": ""}, nil
	}
	return m, nil
}

func (e *Engine) loginByOpenplat(ctx context.Context, sess kugou.Session, code string) (interface{}, error) {
	wxURL := fmt.Sprintf(
		"https://api.weixin.qq.com/sns/oauth2/access_token?appid=%s&secret=%s&code=%s&grant_type=authorization_code",
		wxAppID, wxSecret, code,
	)
	reqHTTP, err := http.NewRequestWithContext(ctx, "POST", wxURL, nil)
	if err != nil {
		return nil, err
	}
	respHTTP, err := e.client.Do(reqHTTP)
	if err != nil {
		return nil, err
	}
	defer respHTTP.Body.Close()
	b, err := io.ReadAll(respHTTP.Body)
	if err != nil {
		return nil, err
	}
	var tokenJSON map[string]interface{}
	if err := json.Unmarshal(b, &tokenJSON); err != nil {
		return nil, err
	}
	wxToken := asString(tokenJSON["access_token"])
	openid := asString(tokenJSON["openid"])
	if wxToken == "" || openid == "" {
		return wxErrJSON(tokenJSON, "微信授权失败"), nil
	}

	dateMs := time.Now().UnixMilli()
	t1Enc := kugou.AESEncrypt(fmt.Sprintf("|%d", dateMs), liteT1Key, liteT1IV).CipherText
	t2Raw := fmt.Sprintf("%s|%s|%s|%s|%d", sess.InstallGUID, t2FixedHash, sess.InstallMac, sess.InstallDev, dateMs)
	t2Enc := kugou.AESEncrypt(t2Raw, liteT2Key, liteT2IV).CipherText

	payloadBytes, _ := json.Marshal(map[string]interface{}{"access_token": wxToken})
	payloadEnc := kugou.AESEncrypt(string(payloadBytes), "", "")
	pkBytes, _ := json.Marshal(map[string]interface{}{"clienttime_ms": dateMs, "key": payloadEnc.TempKey})
	pk := strings.ToUpper(kugou.RSAEncryptNoPadding(string(pkBytes), true))

	body := map[string]interface{}{
		"dev":           sess.InstallDev,
		"force_login":   1,
		"partnerid":     36,
		"clienttime_ms": dateMs,
		"t1":            t1Enc,
		"t2":            t2Enc,
		"t3":            "MCwwLDAsMCwwLDAsMCwwLDA=",
		"openid":        openid,
		"params":        payloadEnc.CipherText,
		"pk":            pk,
	}
	req := kugou.NewPost("/v6/login_by_openplat").
		Base(kugou.DefaultGateway).
		Router(loginRouter).
		Body(body)
	resp, err := kugou.Send(ctx, e.client, sess, req)
	if err != nil {
		return nil, err
	}
	return tryDecryptSecuParams(resp, payloadEnc.TempKey), nil
}
