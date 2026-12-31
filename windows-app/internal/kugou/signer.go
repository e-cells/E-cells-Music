package kugou

import (
	"crypto/md5"
	"encoding/hex"
	"fmt"
	"sort"
	"strings"
)

func sortedKVConcat(params map[string]string) string {
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var sb strings.Builder
	for _, k := range keys {
		sb.WriteString(k)
		sb.WriteByte('=')
		sb.WriteString(params[k])
	}
	return sb.String()
}

// CalcPostSignature computes md5(salt + sorted(k=v) + body + salt).
func CalcPostSignature(queryParams map[string]string, jsonBody, salt string) string {
	var sb strings.Builder
	sb.WriteString(salt)
	sb.WriteString(sortedKVConcat(queryParams))
	if jsonBody != "" {
		sb.WriteString(jsonBody)
	}
	sb.WriteString(salt)
	return MD5Str(sb.String())
}

// CalcPostSignatureBinary computes md5(salt + sorted(k=v) + binaryBody + salt).
func CalcPostSignatureBinary(queryParams map[string]string, binaryBody []byte, salt string) string {
	keys := make([]string, 0, len(queryParams))
	for k := range queryParams {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	h := md5.New()
	_, _ = h.Write([]byte(salt))
	for _, k := range keys {
		_, _ = h.Write([]byte(k))
		_, _ = h.Write([]byte("="))
		_, _ = h.Write([]byte(queryParams[k]))
	}
	_, _ = h.Write(binaryBody)
	_, _ = h.Write([]byte(salt))
	return hex.EncodeToString(h.Sum(nil))
}

// CalcV5Key computes md5(hash + V5KeySalt + AppID + mid + userid).
func CalcV5Key(hash, userid, mid string) string {
	return MD5Str(hash + V5KeySalt + AppID + mid + userid)
}

// CalcWebQRSignature computes md5(WebSignatureSalt + sorted(k=v) + WebSignatureSalt).
func CalcWebQRSignature(params map[string]string) string {
	return MD5Str(WebSignatureSalt + sortedKVConcat(params) + WebSignatureSalt)
}

// CalcLoginKey computes md5(AppID + LiteSalt + ClientVer + clienttime).
func CalcLoginKey(clientTime int64) string {
	return MD5Str(fmt.Sprintf("%s%s%s%d", AppID, LiteSalt, ClientVer, clientTime))
}

// CalcOfficialKey computes md5(OfficialAppID + OfficialSalt + OfficialClientVer + clienttime).
func CalcOfficialKey(clientTime int64) string {
	return MD5Str(fmt.Sprintf("%s%s%s%d", OfficialAppID, OfficialSalt, OfficialClientVer, clientTime))
}

// CalcCloudKey computes md5("musicclound" + hash + pid + cloudSalt).
func CalcCloudKey(hash string, pid int64) string {
	const cloudSalt = "ebd1ac3134c880bda6a2194537843caa0162e2e7"
	return MD5Str(fmt.Sprintf("musicclound%s%d%s", hash, pid, cloudSalt))
}
