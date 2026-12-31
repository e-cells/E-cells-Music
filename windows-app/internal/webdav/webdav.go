package webdav

import (
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/xml"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"path/filepath"
	"strings"
	"time"
)

type Config struct {
	ServerURL           string `json:"serverUrl"`
	Username            string `json:"username"`
	Password            string `json:"password"`
	RootPath            string `json:"rootPath"`
	AllowSelfSignedCert bool   `json:"allowSelfSignedCert"`
	LastSyncTime        string `json:"lastSyncTime,omitempty"`
}

func (c Config) NormalizedServerURL() string {
	raw := strings.TrimSpace(c.ServerURL)
	if raw == "" {
		return ""
	}
	if !strings.HasPrefix(raw, "http://") && !strings.HasPrefix(raw, "https://") {
		raw = "http://" + raw
	}
	return strings.TrimRight(raw, "/")
}

func (c Config) NormalizedRootPath() string {
	p := strings.TrimSpace(c.RootPath)
	if p == "" || p == "/" {
		return "/"
	}
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	return strings.TrimRight(p, "/")
}

func (c Config) AuthHeaders() map[string]string {
	if c.Username == "" && c.Password == "" {
		return nil
	}
	tok := base64.StdEncoding.EncodeToString([]byte(c.Username + ":" + c.Password))
	return map[string]string{"Authorization": "Basic " + tok}
}

type Item struct {
	Path        string `json:"path"`
	Name        string `json:"name"`
	IsDir       bool   `json:"isDir"`
	Size        int64  `json:"size"`
	ContentType string `json:"contentType"`
	IsAudio     bool   `json:"isAudio"`
	Title       string `json:"title,omitempty"`
	Artist      string `json:"artist,omitempty"`
	StreamURL   string `json:"streamUrl,omitempty"`
}

type Client struct {
	cfg  Config
	http *http.Client
}

func NewClient(cfg Config) *Client {
	tr := &http.Transport{
		TLSClientConfig: &tls.Config{InsecureSkipVerify: cfg.AllowSelfSignedCert},
	}
	return &Client{
		cfg:  cfg,
		http: &http.Client{Transport: tr, Timeout: 20 * time.Second},
	}
}

func (c *Client) Config() Config {
	return c.cfg
}

func (c *Client) BuildFileURL(relPath string) string {
	base := c.cfg.NormalizedServerURL()
	if base == "" {
		return ""
	}
	cleaned := path.Clean("/" + strings.ReplaceAll(relPath, "\\", "/"))
	segs := strings.Split(cleaned, "/")
	for i := range segs {
		segs[i] = url.PathEscape(segs[i])
	}
	return base + strings.Join(segs, "/")
}

type davMultistatus struct {
	Responses []struct {
		Href     string `xml:"href"`
		Propstat []struct {
			Prop struct {
				DisplayName   string `xml:"displayname"`
				ContentLength int64  `xml:"getcontentlength"`
				ContentType   string `xml:"getcontenttype"`
				ResourceType  struct {
					Collection *struct{} `xml:"collection"`
				} `xml:"resourcetype"`
			} `xml:"prop"`
		} `xml:"propstat"`
	} `xml:"response"`
}

var audioExts = map[string]bool{
	".mp3": true, ".flac": true, ".wav": true, ".ogg": true,
	".m4a": true, ".aac": true, ".wma": true,
}

func (c *Client) TestConnection(ctx context.Context) error {
	_, err := c.ListDir(ctx, c.cfg.NormalizedRootPath())
	return err
}

// ListDir lists files and folders in a WebDAV directory with Depth: 1.
func (c *Client) ListDir(ctx context.Context, dirPath string) ([]Item, error) {
	if dirPath == "" {
		dirPath = c.cfg.NormalizedRootPath()
	}
	target := c.BuildFileURL(dirPath)
	if !strings.HasSuffix(target, "/") {
		target += "/"
	}
	req, err := http.NewRequestWithContext(ctx, "PROPFIND", target, strings.NewReader(
		`<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:getcontentlength/><d:getcontenttype/><d:resourcetype/></d:prop></d:propfind>`,
	))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Depth", "1")
	req.Header.Set("Content-Type", "application/xml; charset=utf-8")
	for k, v := range c.cfg.AuthHeaders() {
		req.Header.Set(k, v)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 207 && resp.StatusCode != 200 {
		return nil, fmt.Errorf("WebDAV PROPFIND 失败: HTTP %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 16*1024*1024))
	if err != nil {
		return nil, err
	}
	var ms davMultistatus
	if err := xml.Unmarshal(raw, &ms); err != nil {
		return nil, fmt.Errorf("解析 WebDAV XML 失败: %w", err)
	}

	reqParsed, err := url.Parse(target)
	if err != nil {
		return nil, err
	}
	reqClean := strings.TrimRight(reqParsed.Path, "/")
	baseParsed, err := url.Parse(c.cfg.NormalizedServerURL())
	if err != nil {
		return nil, err
	}
	basePrefix := strings.TrimRight(baseParsed.Path, "/")

	items := make([]Item, 0, len(ms.Responses))
	for _, r := range ms.Responses {
		hrefRaw := strings.TrimSpace(r.Href)
		if idx := strings.Index(hrefRaw, "://"); idx > 0 {
			if slash := strings.IndexByte(hrefRaw[idx+3:], '/'); slash >= 0 {
				hrefRaw = hrefRaw[idx+3+slash:]
			}
		}
		hrefDecoded, err := url.PathUnescape(hrefRaw)
		if err != nil {
			hrefDecoded = hrefRaw
		}
		hrefClean := strings.TrimRight(hrefDecoded, "/")
		if hrefClean == reqClean || hrefClean == "" {
			continue // skip current directory self entry
		}
		rel := hrefClean
		if basePrefix != "" && (hrefClean == basePrefix || strings.HasPrefix(hrefClean, basePrefix+"/")) {
			rel = strings.TrimPrefix(hrefClean, basePrefix)
		}
		if !strings.HasPrefix(rel, "/") {
			rel = "/" + rel
		}
		isDir := false
		var size int64
		var ctype, disp string
		for _, ps := range r.Propstat {
			if ps.Prop.ResourceType.Collection != nil {
				isDir = true
			}
			if ps.Prop.ContentLength > 0 {
				size = ps.Prop.ContentLength
			}
			if ps.Prop.ContentType != "" {
				ctype = ps.Prop.ContentType
			}
			if ps.Prop.DisplayName != "" {
				disp = ps.Prop.DisplayName
			}
		}
		name := disp
		if name == "" {
			name = path.Base(rel)
		}
		ext := strings.ToLower(filepath.Ext(name))
		isAudio := !isDir && audioExts[ext]
		title, artist := parseFileTitleArtist(name)
		items = append(items, Item{
			Path:        rel,
			Name:        name,
			IsDir:       isDir,
			Size:        size,
			ContentType: ctype,
			IsAudio:     isAudio,
			Title:       title,
			Artist:      artist,
			StreamURL:   c.BuildFileURL(rel),
		})
	}
	return items, nil
}

// FetchCompanionLyric tries to download a same-name .lrc file next to audioRelPath.
func (c *Client) FetchCompanionLyric(ctx context.Context, audioRelPath string) string {
	ext := path.Ext(audioRelPath)
	lrcPath := strings.TrimSuffix(audioRelPath, ext) + ".lrc"
	req, err := http.NewRequestWithContext(ctx, "GET", c.BuildFileURL(lrcPath), nil)
	if err != nil {
		return ""
	}
	for k, v := range c.cfg.AuthHeaders() {
		req.Header.Set(k, v)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return ""
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, 512*1024))
	if err != nil {
		return ""
	}
	return string(b)
}

// CheckFileExists verifies a cloud file via WebDAV PROPFIND (Depth: 0) first so
// redirected cloud mounts (e.g. AList/OpenList -> 189/Aliyun CDN) do not fail on HEAD 403/405.
// Only explicit 404/410 responses are treated as missing.
func (c *Client) CheckFileExists(ctx context.Context, relPath string) bool {
	target := c.BuildFileURL(relPath)
	if target == "" {
		return false
	}
	// 1. Standard WebDAV PROPFIND Depth: 0 (does not trigger CDN redirect)
	if req, err := http.NewRequestWithContext(ctx, "PROPFIND", target, nil); err == nil {
		req.Header.Set("Depth", "0")
		for k, v := range c.cfg.AuthHeaders() {
			req.Header.Set(k, v)
		}
		if resp, err := c.http.Do(req); err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode == 404 || resp.StatusCode == 410 {
				return false
			}
			if resp.StatusCode >= 200 && resp.StatusCode < 300 {
				return true
			}
		}
	}
	// 2. Fallback: allow playback unless server explicitly reports 404/410
	req, err := http.NewRequestWithContext(ctx, "HEAD", target, nil)
	if err != nil {
		return true
	}
	for k, v := range c.cfg.AuthHeaders() {
		req.Header.Set(k, v)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return true
	}
	_ = resp.Body.Close()
	return resp.StatusCode != 404 && resp.StatusCode != 410
}

func parseFileTitleArtist(name string) (string, string) {
	base := strings.TrimSuffix(name, filepath.Ext(name))
	if parts := strings.SplitN(base, " - ", 2); len(parts) == 2 {
		return strings.TrimSpace(parts[1]), strings.TrimSpace(parts[0])
	}
	return base, "WebDAV 音乐"
}
