package kugou

import (
	"bytes"
	"compress/zlib"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"strings"
)

const randomChars = "1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ"

// RandomString generates an uppercase alphanumeric random string of the given length.
func RandomString(length int) string {
	if length <= 0 {
		return ""
	}
	buf := make([]byte, length)
	rb := make([]byte, length)
	_, _ = rand.Read(rb)
	for i := 0; i < length; i++ {
		buf[i] = randomChars[int(rb[i])%len(randomChars)]
	}
	return string(buf)
}

// RandomHex32 generates a 32-char lowercase hex UUID-like identifier.
func RandomHex32() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// MD5Str returns lowercase hex MD5; empty input returns empty string (matching KuGou quirk).
func MD5Str(input string) string {
	if input == "" {
		return ""
	}
	sum := md5.Sum([]byte(input))
	return hex.EncodeToString(sum[:])
}

// CalcNewMid treats MD5(guid) as unsigned 128-bit integer in decimal string form.
func CalcNewMid(guid string) string {
	h := MD5Str(guid)
	if h == "" {
		return "0"
	}
	v := new(big.Int)
	v.SetString(h, 16)
	return v.String()
}

// DecodeLyrics decodes KuGou KRC base64 payload into UTF-8 text.
func DecodeLyrics(base64Str string) string {
	if base64Str == "" {
		return ""
	}
	raw, err := base64.StdEncoding.DecodeString(base64Str)
	if err != nil || len(raw) <= 4 {
		return ""
	}
	enKey := [16]byte{
		64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105,
	}
	krc := make([]byte, len(raw)-4)
	for i, b := range raw[4:] {
		krc[i] = b ^ enKey[i%len(enKey)]
	}
	zr, err := zlib.NewReader(bytes.NewReader(krc))
	if err != nil {
		return ""
	}
	defer zr.Close()
	out, err := io.ReadAll(io.LimitReader(zr, 4*1024*1024))
	if err != nil {
		return ""
	}
	return string(out)
}

// AESEncryptResult holds ciphertext and the temporary key used.
type AESEncryptResult struct {
	CipherText string
	TempKey    string
}

func pkcs7Pad(data []byte, blockSize int) []byte {
	pad := blockSize - (len(data) % blockSize)
	out := make([]byte, len(data)+pad)
	copy(out, data)
	for i := len(data); i < len(out); i++ {
		out[i] = byte(pad)
	}
	return out
}

func pkcs7Unpad(data []byte, blockSize int) ([]byte, error) {
	if len(data) == 0 || len(data)%blockSize != 0 {
		return nil, errors.New("invalid pkcs7 data length")
	}
	pad := int(data[len(data)-1])
	if pad <= 0 || pad > blockSize {
		return nil, errors.New("invalid pkcs7 padding byte")
	}
	for i := len(data) - pad; i < len(data); i++ {
		if int(data[i]) != pad {
			return nil, errors.New("invalid pkcs7 padding content")
		}
	}
	return data[:len(data)-pad], nil
}

func aesCBCEncrypt(plain, key, iv []byte) ([]byte, error) {
	if len(iv) < aes.BlockSize {
		return nil, errors.New("invalid iv length")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	padded := pkcs7Pad(plain, aes.BlockSize)
	out := make([]byte, len(padded))
	mode := cipher.NewCBCEncrypter(block, iv[:aes.BlockSize])
	mode.CryptBlocks(out, padded)
	return out, nil
}

func aesCBCDecrypt(ciphertext, key, iv []byte) ([]byte, error) {
	if len(iv) < aes.BlockSize {
		return nil, errors.New("invalid iv length")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	if len(ciphertext) == 0 || len(ciphertext)%aes.BlockSize != 0 {
		return nil, errors.New("invalid ciphertext block size")
	}
	out := make([]byte, len(ciphertext))
	mode := cipher.NewCBCDecrypter(block, iv[:aes.BlockSize])
	mode.CryptBlocks(out, ciphertext)
	return pkcs7Unpad(out, aes.BlockSize)
}

// AESEncrypt performs AES-256-CBC with PKCS7 padding, returning lowercase hex.
func AESEncrypt(data, key, iv string) AESEncryptResult {
	var actualKey, actualIV, tempKey string
	if key != "" && iv != "" {
		actualKey = key
		actualIV = iv
		tempKey = key
	} else {
		if key != "" {
			tempKey = key
		} else {
			tempKey = strings.ToLower(RandomString(16))
		}
		md5k := MD5Str(tempKey)
		actualKey = md5k
		actualIV = md5k[len(md5k)-16:]
	}
	encrypted, err := aesCBCEncrypt([]byte(data), []byte(actualKey), []byte(actualIV))
	if err != nil {
		return AESEncryptResult{TempKey: tempKey}
	}
	return AESEncryptResult{
		CipherText: hex.EncodeToString(encrypted),
		TempKey:    tempKey,
	}
}

// AESDecrypt decrypts hex AES-256-CBC data using tempKey.
func AESDecrypt(hexData, key string) (string, error) {
	md5k := MD5Str(key)
	if len(md5k) < 32 {
		return "", errors.New("empty decrypt key")
	}
	iv := md5k[len(md5k)-16:]
	raw, err := hex.DecodeString(hexData)
	if err != nil {
		return "", err
	}
	plain, err := aesCBCDecrypt(raw, []byte(md5k), []byte(iv))
	if err != nil {
		return "", err
	}
	return string(plain), nil
}

// PlaylistAESEncrypt performs AES-128-CBC with base64 ciphertext.
func PlaylistAESEncrypt(jsonStr string) AESEncryptResult {
	tempKey := strings.ToLower(RandomString(6))
	md5k := MD5Str(tempKey)
	encKey := md5k[:16]
	iv := md5k[16:32]
	encrypted, err := aesCBCEncrypt([]byte(jsonStr), []byte(encKey), []byte(iv))
	if err != nil {
		return AESEncryptResult{TempKey: tempKey}
	}
	return AESEncryptResult{
		CipherText: base64.StdEncoding.EncodeToString(encrypted),
		TempKey:    tempKey,
	}
}

// PlaylistAESDecrypt decrypts base64 AES-128-CBC data using tempKey.
func PlaylistAESDecrypt(base64Data, key string) (string, error) {
	md5k := MD5Str(key)
	if len(md5k) < 32 {
		return "", errors.New("empty playlist decrypt key")
	}
	encKey := md5k[:16]
	iv := md5k[16:32]
	raw, err := base64.StdEncoding.DecodeString(base64Data)
	if err != nil {
		return "", err
	}
	plain, err := aesCBCDecrypt(raw, []byte(encKey), []byte(iv))
	if err != nil {
		return "", err
	}
	return string(plain), nil
}

func parseRSAPublicKey(isLite bool) (*rsa.PublicKey, error) {
	pemStr := PublicRSAKeyPEM
	if isLite {
		pemStr = PublicLiteRSAKeyPEM
	}
	block, _ := pem.Decode([]byte(pemStr))
	if block == nil {
		return nil, errors.New("failed to decode RSA PEM")
	}
	pub, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	rsaPub, ok := pub.(*rsa.PublicKey)
	if !ok {
		return nil, errors.New("not an RSA public key")
	}
	return rsaPub, nil
}

// RSAEncryptNoPadding performs raw textbook RSA modular exponentiation with right zero-padding.
func RSAEncryptNoPadding(data string, isLite bool) string {
	pub, err := parseRSAPublicKey(isLite)
	if err != nil {
		return ""
	}
	keySize := pub.Size()
	padded := make([]byte, keySize)
	dataBytes := []byte(data)
	copyLen := len(dataBytes)
	if copyLen > keySize {
		copyLen = keySize
	}
	copy(padded[:copyLen], dataBytes[:copyLen])

	m := new(big.Int).SetBytes(padded)
	e := big.NewInt(int64(pub.E))
	c := new(big.Int).Exp(m, e, pub.N)
	resBytes := c.Bytes()

	out := make([]byte, keySize)
	r := len(resBytes)
	if r > keySize {
		r = keySize
	}
	copy(out[keySize-r:], resBytes[:r])
	return hex.EncodeToString(out)
}

// RSAEncryptPKCS1 performs standard PKCS#1 v1.5 RSA encryption returning lowercase hex.
func RSAEncryptPKCS1(data string, isLite bool) string {
	pub, err := parseRSAPublicKey(isLite)
	if err != nil {
		return ""
	}
	encrypted, err := rsa.EncryptPKCS1v15(rand.Reader, pub, []byte(data))
	if err != nil {
		return ""
	}
	return hex.EncodeToString(encrypted)
}
