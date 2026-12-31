package downloader

import (
	"bytes"
	"crypto/sha256"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestChunkedDownloadIntegrity(t *testing.T) {
	// Generate deterministic 3 MB payload (exceeds default 2 MB chunk threshold)
	payload := make([]byte, 3*1024*1024+12345)
	for i := range payload {
		payload[i] = byte((i*31 + 7) & 0xFF)
	}
	wantHash := sha256.Sum256(payload)

	var rangeCalls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Accept-Ranges", "bytes")
		if r.Method == http.MethodHead {
			w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
			w.WriteHeader(http.StatusOK)
			return
		}
		rng := r.Header.Get("Range")
		if strings.HasPrefix(rng, "bytes=") {
			parts := strings.Split(strings.TrimPrefix(rng, "bytes="), "-")
			start, _ := strconv.Atoi(parts[0])
			end := len(payload) - 1
			if len(parts) > 1 && parts[1] != "" {
				end, _ = strconv.Atoi(parts[1])
			}
			if end >= len(payload) {
				end = len(payload) - 1
			}
			rangeCalls.Add(1)
			chunk := payload[start : end+1]
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, len(payload)))
			w.Header().Set("Content-Length", strconv.Itoa(len(chunk)))
			w.WriteHeader(http.StatusPartialContent)
			_, _ = w.Write(chunk)
			return
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
		_, _ = w.Write(payload)
	}))
	defer srv.Close()

	tmpDir := t.TempDir()
	mgr := NewManager(tmpDir, filepath.Join(tmpDir, "dl"), nil)
	defer mgr.Close()

	done := make(chan TaskStatus, 1)
	mgr.SetOnTaskUpdate(func(ts TaskStatus) {
		if ts.Status == "completed" || ts.Status == "failed" {
			select {
			case done <- ts:
			default:
			}
		}
	})

	mgr.EnqueueDownload(DownloadedItem{
		Hash:    "chunk_test_hash",
		Title:   "ChunkSong",
		Artist:  "Tester",
		Quality: "flac",
	}, "high", srv.URL+"/test.flac", nil)

	select {
	case st := <-done:
		if st.Status != "completed" {
			t.Fatalf("expected completed, got %s (err=%s)", st.Status, st.Error)
		}
		if st.Threads != 4 {
			t.Fatalf("expected 4 chunk threads, got %d", st.Threads)
		}
		if st.RequestedQuality != "high" || st.Quality != "flac" {
			t.Fatalf("unexpected quality fields: req=%s actual=%s", st.RequestedQuality, st.Quality)
		}
	case <-time.After(15 * time.Second):
		t.Fatal("chunked download timed out")
	}

	if rangeCalls.Load() < 4 {
		t.Fatalf("expected at least 4 range requests, got %d", rangeCalls.Load())
	}

	items := mgr.Items()
	if len(items) != 1 {
		t.Fatalf("expected 1 downloaded item, got %d", len(items))
	}
	gotBytes, err := os.ReadFile(items[0].FilePath)
	if err != nil {
		t.Fatalf("read downloaded file: %v", err)
	}
	if sha256.Sum256(gotBytes) != wantHash {
		t.Fatalf("downloaded file SHA256 mismatch (len=%d want=%d)", len(gotBytes), len(payload))
	}
}

func TestSingleStreamFallbackWhenNoRange(t *testing.T) {
	payload := bytes.Repeat([]byte("ECellsMusicAudio"), 1024)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(payload)
	}))
	defer srv.Close()

	tmpDir := t.TempDir()
	mgr := NewManager(tmpDir, filepath.Join(tmpDir, "dl"), nil)
	defer mgr.Close()

	done := make(chan TaskStatus, 1)
	mgr.SetOnTaskUpdate(func(ts TaskStatus) {
		if ts.Status == "completed" || ts.Status == "failed" {
			select {
			case done <- ts:
			default:
			}
		}
	})

	mgr.EnqueueDownload(DownloadedItem{
		Hash:    "single_test_hash",
		Title:   "SingleSong",
		Artist:  "Tester",
		Quality: "320",
	}, "320", srv.URL+"/song.mp3", nil)

	select {
	case st := <-done:
		if st.Status != "completed" {
			t.Fatalf("expected completed, got %s (err=%s)", st.Status, st.Error)
		}
		if st.Threads != 1 {
			t.Fatalf("expected 1 thread for fallback, got %d", st.Threads)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("single download timed out")
	}

	items := mgr.Items()
	if len(items) != 1 || items[0].FileSize != int64(len(payload)) {
		t.Fatalf("unexpected downloaded items: %+v", items)
	}
}
