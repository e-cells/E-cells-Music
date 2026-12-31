package covercache

import (
	"container/list"
	"context"
	"crypto/md5"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"ecellsmusic/internal/config"
	"ecellsmusic/internal/downloader"
	"ecellsmusic/internal/tagger"
)

type memItem struct {
	key  string
	data []byte
	mime string
}

// Cache implements 3-tier artwork caching: Embedded > Memory LRU > 200MB Disk LRU > Cloud CDN.
type Cache struct {
	mu       sync.Mutex
	diskDir  string
	maxItems int
	ll       *list.List
	entries  map[string]*list.Element
	client   *http.Client
	lruCh    chan struct{}
}

func isBlockedCoverIP(ip net.IP) bool {
	return ip == nil || ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified()
}

func NewCache(diskDir string) *Cache {
	_ = os.MkdirAll(diskDir, 0755)
	dialer := &net.Dialer{Timeout: 8 * time.Second}
	tr := &http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(addr)
			if err != nil {
				return nil, err
			}
			ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
			if err != nil || len(ips) == 0 {
				return nil, errors.New("resolve failed")
			}
			for _, ipAddr := range ips {
				if isBlockedCoverIP(ipAddr.IP) {
					return nil, errors.New("blocked private address")
				}
			}
			return dialer.DialContext(ctx, network, net.JoinHostPort(ips[0].IP.String(), port))
		},
	}
	c := &Cache{
		diskDir:  diskDir,
		maxItems: config.ImageMemMaxCount,
		ll:       list.New(),
		entries:  make(map[string]*list.Element),
		lruCh:    make(chan struct{}, 1),
		client: &http.Client{
			Transport: tr,
			Timeout:   12 * time.Second,
			CheckRedirect: func(req *http.Request, via []*http.Request) error {
				if len(via) >= 5 {
					return errors.New("too many redirects")
				}
				if req.URL.Scheme != "http" && req.URL.Scheme != "https" {
					return errors.New("invalid redirect scheme")
				}
				return nil
			},
		},
	}
	go func() {
		for range c.lruCh {
			_, _ = downloader.EnforceDirLRU(c.diskDir, config.ImageDiskMaxBytes)
		}
	}()
	return c
}

func cacheKey(raw string) string {
	sum := md5.Sum([]byte(raw))
	return hex.EncodeToString(sum[:])
}

func (c *Cache) getMem(key string) ([]byte, string, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if el, ok := c.entries[key]; ok {
		c.ll.MoveToFront(el)
		it := el.Value.(*memItem)
		return it.data, it.mime, true
	}
	return nil, "", false
}

func (c *Cache) putMem(key string, data []byte, mime string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if el, ok := c.entries[key]; ok {
		c.ll.MoveToFront(el)
		it := el.Value.(*memItem)
		it.data = data
		it.mime = mime
		return
	}
	el := c.ll.PushFront(&memItem{key: key, data: data, mime: mime})
	c.entries[key] = el
	for c.ll.Len() > c.maxItems {
		back := c.ll.Back()
		if back == nil {
			break
		}
		c.ll.Remove(back)
		delete(c.entries, back.Value.(*memItem).key)
	}
}

func detectImageMIME(b []byte) string {
	if tagger.IsPNG(b) {
		return "image/png"
	}
	if len(b) >= 12 && string(b[:4]) == "RIFF" && string(b[8:12]) == "WEBP" {
		return "image/webp"
	}
	return "image/jpeg"
}

// GetFromLocalPath extracts embedded or companion artwork from a local audio file.
func (c *Cache) GetFromLocalPath(localPath string) ([]byte, string, bool) {
	key := cacheKey("local:" + localPath)
	if data, mime, ok := c.getMem(key); ok {
		return data, mime, true
	}
	meta := tagger.ReadMetadata(localPath)
	if len(meta.CoverBytes) > 0 {
		mime := detectImageMIME(meta.CoverBytes)
		c.putMem(key, meta.CoverBytes, mime)
		return meta.CoverBytes, mime, true
	}
	// Companion .jpg / .png
	base := strings.TrimSuffix(localPath, filepath.Ext(localPath))
	for _, ext := range []string{".jpg", ".png", ".jpeg"} {
		if b, err := os.ReadFile(base + ext); err == nil && len(b) > 0 {
			mime := detectImageMIME(b)
			c.putMem(key, b, mime)
			return b, mime, true
		}
	}
	return nil, "", false
}

// FetchURL retrieves cover bytes with memory + disk LRU caching and proper NetEase/KuGou headers.
func (c *Cache) FetchURL(ctx context.Context, rawURL string) ([]byte, string, error) {
	rawURL = strings.ReplaceAll(strings.TrimSpace(rawURL), "{size}", "400")
	if rawURL == "" {
		return nil, "", os.ErrNotExist
	}
	if u, err := url.Parse(rawURL); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return nil, "", os.ErrInvalid
	}
	key := cacheKey(rawURL)
	if data, mime, ok := c.getMem(key); ok {
		return data, mime, nil
	}

	diskPath := filepath.Join(c.diskDir, key+".img")
	if b, err := os.ReadFile(diskPath); err == nil && len(b) > 16 {
		mime := detectImageMIME(b)
		c.putMem(key, b, mime)
		return b, mime, nil
	}

	req, err := http.NewRequestWithContext(ctx, "GET", rawURL, nil)
	if err != nil {
		return nil, "", err
	}
	lower := strings.ToLower(rawURL)
	if strings.Contains(lower, "126.net") || strings.Contains(lower, "163.com") {
		req.Header.Set("User-Agent", config.NetEaseUA)
		req.Header.Set("Referer", config.NetEaseReferer)
	} else {
		req.Header.Set("User-Agent", config.KugouUserAgent)
	}

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, "", os.ErrNotExist
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, 8*1024*1024))
	if err != nil || len(b) == 0 {
		return nil, "", os.ErrNotExist
	}
	mime := detectImageMIME(b)
	c.putMem(key, b, mime)
	tmpPath := fmt.Sprintf("%s.%d.tmp", diskPath, time.Now().UnixNano())
	if os.WriteFile(tmpPath, b, 0644) == nil {
		if os.Rename(tmpPath, diskPath) != nil {
			_ = os.Remove(tmpPath)
		}
	}
	select {
	case c.lruCh <- struct{}{}:
	default:
	}
	return b, mime, nil
}

// ClearDisk deletes all cached cover images and clears memory cache.
func (c *Cache) ClearDisk() error {
	c.mu.Lock()
	c.ll.Init()
	c.entries = make(map[string]*list.Element)
	c.mu.Unlock()
	entries, err := os.ReadDir(c.diskDir)
	if err != nil {
		return err
	}
	for _, e := range entries {
		_ = os.Remove(filepath.Join(c.diskDir, e.Name()))
	}
	return nil
}
