package kugou

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
)

// PercentEncodeRFC3986 matches .NET Uri.EscapeDataString and Rust transport.
func PercentEncodeRFC3986(s string) string {
	var sb strings.Builder
	sb.Grow(len(s))
	for i := 0; i < len(s); i++ {
		b := s[i]
		if (b >= 'A' && b <= 'Z') ||
			(b >= 'a' && b <= 'z') ||
			(b >= '0' && b <= '9') ||
			b == '-' || b == '.' || b == '_' || b == '~' {
			sb.WriteByte(b)
		} else {
			sb.WriteString(fmt.Sprintf("%%%02X", b))
		}
	}
	return sb.String()
}

func buildQuery(params map[string]string) string {
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		parts = append(parts, PercentEncodeRFC3986(k)+"="+PercentEncodeRFC3986(params[k]))
	}
	return strings.Join(parts, "&")
}

func replaceSizePlaceholders(v interface{}) interface{} {
	switch x := v.(type) {
	case string:
		if strings.Contains(x, "{size}") {
			return strings.ReplaceAll(x, "{size}", "400")
		}
		return x
	case []interface{}:
		for i := range x {
			x[i] = replaceSizePlaceholders(x[i])
		}
		return x
	case map[string]interface{}:
		for k, val := range x {
			x[k] = replaceSizePlaceholders(val)
		}
		return x
	default:
		return v
	}
}

func toInt64Ptr(v interface{}) (int64, bool) {
	switch n := v.(type) {
	case float64:
		return int64(n), true
	case int64:
		return n, true
	case int:
		return int64(n), true
	case json.Number:
		if i, err := n.Int64(); err == nil {
			return i, true
		}
	case string:
		if i, err := strconv.ParseInt(n, 10, 64); err == nil {
			return i, true
		}
	}
	return 0, false
}

// ParseAPIResponse unwraps KuGou response envelope (promoting `data` on status 1/200 & errcode 0).
func ParseAPIResponse(root interface{}) (interface{}, bool) {
	root = replaceSizePlaceholders(root)
	m, ok := root.(map[string]interface{})
	if !ok {
		return root, true
	}

	status, hasStatus := toInt64Ptr(m["status"])
	errCode, hasErr := toInt64Ptr(m["error_code"])
	if !hasErr {
		errCode, hasErr = toInt64Ptr(m["errcode"])
	}

	success := hasStatus && (status == 1 || status == 200) && (!hasErr || errCode == 0)
	if !success {
		return root, false
	}

	data, hasData := m["data"]
	if hasData && data != nil {
		if dm, isMap := data.(map[string]interface{}); isMap {
			if _, exists := dm["status"]; !exists {
				dm["status"] = status
			}
			_, hasEC := dm["error_code"]
			_, hasE := dm["errcode"]
			if !hasEC && !hasE {
				if hasErr {
					dm["error_code"] = errCode
				} else {
					dm["error_code"] = int64(0)
				}
			}
			return dm, true
		}
		return data, true
	}
	return root, true
}

// Send signs and executes a KuGou upstream request.
func Send(ctx context.Context, client *http.Client, session Session, req *Request) (interface{}, error) {
	now := time.Now().Unix()

	dfid := session.DFID
	if req.SpecificDFID != "" {
		dfid = req.SpecificDFID
	}
	if v, ok := req.SessionOverrides["dfid"]; ok && v != "" {
		dfid = v
	}
	mid, uuid := DeriveDeviceIdentity(dfid)

	userid := session.UserID
	if v, ok := req.SessionOverrides["userid"]; ok && v != "" {
		userid = v
	}
	token := session.Token
	if v, ok := req.SessionOverrides["token"]; ok && v != "" {
		token = v
	}

	merged := make(map[string]string, len(req.Params)+10)
	for k, v := range req.Params {
		merged[k] = v
	}
	if !req.ClearDefaultParams {
		setDefault := func(k, v string) {
			if _, exists := merged[k]; !exists {
				merged[k] = v
			}
		}
		setDefault("appid", AppID)
		setDefault("clientver", ClientVer)
		setDefault("dfid", dfid)
		setDefault("mid", mid)
		setDefault("uuid", uuid)
		setDefault("userid", userid)
		setDefault("clienttime", strconv.FormatInt(now, 10))
		if token != "" {
			setDefault("token", token)
		}
	}

	if req.SignatureType == SigV5 {
		if hash, ok := merged["hash"]; ok {
			paramMid := mid
			if v, ok := merged["mid"]; ok {
				paramMid = v
			}
			paramUID := userid
			if v, ok := merged["userid"]; ok {
				paramUID = v
			}
			merged["key"] = CalcV5Key(hash, paramUID, paramMid)
		}
	}

	var jsonBody string
	var bodyBytes []byte
	if req.HasRawBody {
		jsonBody = req.RawBody
		bodyBytes = []byte(req.RawBody)
	} else if req.BinaryBody != nil {
		jsonBody = base64.StdEncoding.EncodeToString(req.BinaryBody)
		bodyBytes = req.BinaryBody
	} else if req.JSONBody != nil {
		b, err := json.Marshal(req.JSONBody)
		if err != nil {
			return nil, fmt.Errorf("marshal body: %w", err)
		}
		jsonBody = string(b)
		bodyBytes = b
	}

	if !req.NotSignature && req.SignatureType != SigNone {
		salt := LiteSalt
		if req.SignatureType == SigOfficialAndroid {
			salt = OfficialSalt
		}
		var sig string
		if req.SignatureType == SigWeb {
			sig = CalcWebQRSignature(merged)
		} else if req.BinaryBody != nil {
			sig = CalcPostSignatureBinary(merged, req.BinaryBody, salt)
		} else {
			sig = CalcPostSignature(merged, jsonBody, salt)
		}
		if sig != "" {
			merged["signature"] = sig
		}
	}

	base := req.BaseURL
	if base == "" {
		base = DefaultGateway
	}
	base = strings.TrimRight(base, "/")
	path := strings.TrimLeft(req.Path, "/")
	fullURL := fmt.Sprintf("%s/%s?%s", base, path, buildQuery(merged))

	var bodyReader io.Reader
	if req.Method != "GET" && len(bodyBytes) > 0 {
		bodyReader = bytes.NewReader(bodyBytes)
	}

	httpReq, err := http.NewRequestWithContext(ctx, req.Method, fullURL, bodyReader)
	if err != nil {
		return nil, err
	}

	if req.SpecificRouter != "" {
		httpReq.Header.Set("x-router", req.SpecificRouter)
	}
	hasCustomUA := false
	for k := range req.CustomHeaders {
		if strings.EqualFold(k, "user-agent") {
			hasCustomUA = true
			break
		}
	}
	if !hasCustomUA {
		httpReq.Header.Set("User-Agent", UserAgent)
	}
	httpReq.Header.Set("Accept-Encoding", "gzip")
	httpReq.Header.Set("dfid", dfid)
	httpReq.Header.Set("mid", mid)
	if ct, ok := merged["clienttime"]; ok {
		httpReq.Header.Set("clienttime", ct)
	}
	httpReq.Header.Set("kg-rc", KgRC)
	httpReq.Header.Set("kg-thash", KgThash)
	httpReq.Header.Set("kg-rec", KgRec)
	httpReq.Header.Set("kg-rf", KgRF)
	httpReq.Header.Set("Cookie", fmt.Sprintf(
		"userid=%s; token=%s; vip_type=%s; vip_token=%s",
		session.UserID, session.Token, session.VipType, session.VipToken,
	))
	for k, v := range req.CustomHeaders {
		httpReq.Header.Set(k, v)
	}
	if req.Method != "GET" && len(bodyBytes) > 0 {
		ct := req.ContentType
		if ct == "" {
			ct = "application/json"
		}
		httpReq.Header.Set("Content-Type", ct)
	}

	resp, err := client.Do(httpReq)
	if err != nil {
		return nil, fmt.Errorf("upstream request failed: %w", err)
	}
	defer resp.Body.Close()

	var reader io.Reader = resp.Body
	if strings.EqualFold(resp.Header.Get("Content-Encoding"), "gzip") {
		gz, err := gzip.NewReader(resp.Body)
		if err == nil {
			defer gz.Close()
			reader = gz
		}
	}
	rawBytes, err := io.ReadAll(io.LimitReader(reader, 16*1024*1024))
	if err != nil {
		return nil, fmt.Errorf("read response: %w", err)
	}

	var parsed interface{}
	if err := json.Unmarshal(rawBytes, &parsed); err != nil {
		parsed = map[string]interface{}{
			"__raw_base64__": base64.StdEncoding.EncodeToString(rawBytes),
		}
	}
	out, _ := ParseAPIResponse(parsed)
	return out, nil
}
