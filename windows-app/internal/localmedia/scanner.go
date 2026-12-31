package localmedia

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"io/fs"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"

	"ecellsmusic/internal/tagger"
)

type LocalSong struct {
	ID         string `json:"id"`
	Path       string `json:"path"`
	Title      string `json:"title"`
	Artist     string `json:"artist"`
	Album      string `json:"album"`
	DurationMs int64  `json:"durationMs"`
	FileSize   int64  `json:"fileSize"`
	HasCover   bool   `json:"hasCover"`
	HasLyrics  bool   `json:"hasLyrics"`
}

var supportedExts = map[string]bool{
	".mp3": true, ".flac": true, ".wav": true, ".ogg": true,
	".m4a": true, ".aac": true, ".wma": true,
}

type ProgressFunc func(done, total int)

// ScanDirs recursively scans audio files across roots using a bounded goroutine pool.
func ScanDirs(ctx context.Context, roots []string, onProgress ProgressFunc) ([]LocalSong, error) {
	type fileEntry struct {
		path string
		size int64
	}
	var files []fileEntry
	seen := make(map[string]bool)

	for _, root := range roots {
		root = strings.TrimSpace(root)
		if root == "" {
			continue
		}
		_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			select {
			case <-ctx.Done():
				return ctx.Err()
			default:
			}
			if d.IsDir() {
				return nil
			}
			ext := strings.ToLower(filepath.Ext(p))
			if !supportedExts[ext] {
				return nil
			}
			norm := strings.ToLower(filepath.Clean(p))
			if seen[norm] {
				return nil
			}
			seen[norm] = true
			var sz int64
			if info, ierr := d.Info(); ierr == nil {
				sz = info.Size()
			}
			files = append(files, fileEntry{path: p, size: sz})
			return nil
		})
	}

	total := len(files)
	if total == 0 {
		return []LocalSong{}, nil
	}
	if onProgress != nil {
		onProgress(0, total)
	}

	out := make([]LocalSong, total)
	var done int64
	jobs := make(chan int, total)
	for i := 0; i < total; i++ {
		jobs <- i
	}
	close(jobs)

	workers := 6
	if total < workers {
		workers = total
	}
	var wg sync.WaitGroup
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for idx := range jobs {
				select {
				case <-ctx.Done():
					return
				default:
				}
				fe := files[idx]
				meta := tagger.ReadMetadata(fe.path)
				h := md5.Sum([]byte(strings.ToLower(fe.path)))
				out[idx] = LocalSong{
					ID:         "local_" + hex.EncodeToString(h[:8]),
					Path:       fe.path,
					Title:      meta.Title,
					Artist:     meta.Artist,
					Album:      meta.Album,
					DurationMs: meta.DurationMs,
					FileSize:   fe.size,
					HasCover:   len(meta.CoverBytes) > 0,
					HasLyrics:  strings.TrimSpace(meta.Lyrics) != "",
				}
				cur := int(atomic.AddInt64(&done, 1))
				if onProgress != nil && (cur%5 == 0 || cur == total) {
					onProgress(cur, total)
				}
			}
		}()
	}
	wg.Wait()
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}

	sort.Slice(out, func(i, j int) bool {
		return strings.ToLower(out[i].Title) < strings.ToLower(out[j].Title)
	})
	return out, nil
}
