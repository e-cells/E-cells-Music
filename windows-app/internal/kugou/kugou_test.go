package kugou

import (
	"bytes"
	"compress/zlib"
	"encoding/base64"
	"testing"
)

func TestMD5AndMid(t *testing.T) {
	if MD5Str("") != "" {
		t.Fatalf("empty string md5 must be empty")
	}
	if got := MD5Str("abc"); got != "900150983cd24fb0d6963f7d28e17f72" {
		t.Fatalf("unexpected md5: %s", got)
	}
	mid := CalcNewMid("testdfid")
	if len(mid) < 30 {
		t.Fatalf("unexpected mid length: %s", mid)
	}
}

func TestAESAndRSARoundtrip(t *testing.T) {
	plain := "hello 易格音乐 🎵"
	enc := AESEncrypt(plain, "", "")
	dec, err := AESDecrypt(enc.CipherText, enc.TempKey)
	if err != nil || dec != plain {
		t.Fatalf("aes256 roundtrip failed: dec=%q err=%v", dec, err)
	}

	pl := `{"brand":"Windows","imei":"abc123"}`
	penc := PlaylistAESEncrypt(pl)
	pdec, err := PlaylistAESDecrypt(penc.CipherText, penc.TempKey)
	if err != nil || pdec != pl {
		t.Fatalf("aes128 roundtrip failed: dec=%q err=%v", pdec, err)
	}

	rsaNoPad := RSAEncryptNoPadding(`{"clienttime_ms":1,"key":"abc"}`, true)
	if len(rsaNoPad) != 256 {
		t.Fatalf("expected 256 hex chars for RSA no-padding, got %d", len(rsaNoPad))
	}
	rsaPkcs := RSAEncryptPKCS1(`{"aes":"abc","uid":"0","token":""}`, true)
	if len(rsaPkcs) != 256 {
		t.Fatalf("expected 256 hex chars for RSA pkcs1, got %d", len(rsaPkcs))
	}
}

func TestDecodeLyricsKRC(t *testing.T) {
	sample := "[0,1000]<0,500,0>你<500,500,0>好"
	var zbuf bytes.Buffer
	zw := zlib.NewWriter(&zbuf)
	_, _ = zw.Write([]byte(sample))
	_ = zw.Close()

	enKey := [16]byte{64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105}
	raw := make([]byte, 4+zbuf.Len())
	copy(raw[:4], []byte("krc1"))
	for i, b := range zbuf.Bytes() {
		raw[4+i] = b ^ enKey[i%16]
	}
	got := DecodeLyrics(base64.StdEncoding.EncodeToString(raw))
	if got != sample {
		t.Fatalf("krc decode mismatch: got %q want %q", got, sample)
	}
}

func TestSignatures(t *testing.T) {
	params := map[string]string{"b": "2", "a": "1"}
	sig := CalcPostSignature(params, "", LiteSalt)
	want := MD5Str(LiteSalt + "a=1b=2" + LiteSalt)
	if sig != want {
		t.Fatalf("sig mismatch: got %s want %s", sig, want)
	}

	v5 := CalcV5Key("abc123", "user1", "mid456")
	if len(v5) != 32 {
		t.Fatalf("bad v5 key: %s", v5)
	}

	enc := PercentEncodeRFC3986("周杰伦 a&b")
	if enc != "%E5%91%A8%E6%9D%B0%E4%BC%A6%20a%26b" {
		t.Fatalf("unexpected rfc3986 encoding: %s", enc)
	}
}

func TestParseAPIResponse(t *testing.T) {
	root := map[string]interface{}{
		"status":     float64(1),
		"error_code": float64(0),
		"data": map[string]interface{}{
			"pic": "http://img.kugou.com/{size}/a.jpg",
		},
	}
	out, ok := ParseAPIResponse(root)
	if !ok {
		t.Fatalf("expected success")
	}
	m := out.(map[string]interface{})
	if m["pic"] != "http://img.kugou.com/400/a.jpg" {
		t.Fatalf("size placeholder not replaced: %v", m["pic"])
	}
}
