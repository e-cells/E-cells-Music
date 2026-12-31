package tagger

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestEmbedAndReadMP3Tags(t *testing.T) {
	dir := t.TempDir()
	mp3Path := filepath.Join(dir, "sample.mp3")
	// Minimal dummy MP3 frame bytes
	if err := os.WriteFile(mp3Path, []byte{0xFF, 0xFB, 0x90, 0x64, 0x00, 0x00}, 0644); err != nil {
		t.Fatal(err)
	}
	cover := []byte{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	want := TrackMetadata{
		Title:      "稻香",
		Artist:     "周杰伦",
		Album:      "魔杰座",
		Lyrics:     "[00:01.00]对这个世界如果你有太多的抱怨",
		CoverBytes: cover,
	}
	if err := EmbedAndWriteCompanions(mp3Path, want, true, true); err != nil {
		t.Fatalf("embed mp3 failed: %v", err)
	}
	got := ReadMetadata(mp3Path)
	if got.Title != want.Title || got.Artist != want.Artist || got.Album != want.Album {
		t.Fatalf("mp3 tags mismatch: got=%+v want=%+v", got, want)
	}
	if got.Lyrics != want.Lyrics {
		t.Fatalf("mp3 lyrics mismatch: got=%q want=%q", got.Lyrics, want.Lyrics)
	}
	if !bytes.Equal(got.CoverBytes, cover) {
		t.Fatalf("mp3 cover mismatch: got %d bytes want %d", len(got.CoverBytes), len(cover))
	}
	if _, err := os.Stat(filepath.Join(dir, "sample.lrc")); err != nil {
		t.Fatalf("companion .lrc not created: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, "sample.png")); err != nil {
		t.Fatalf("companion .png not created: %v", err)
	}
}

func TestEmbedAndReadFLACTags(t *testing.T) {
	dir := t.TempDir()
	flacPath := filepath.Join(dir, "lossless.flac")
	// Minimal FLAC header with 34-byte STREAMINFO (marked last) + dummy frame
	var buf bytes.Buffer
	buf.WriteString("fLaC")
	buf.Write([]byte{0x80, 0x00, 0x00, 34})
	buf.Write(make([]byte, 34))
	buf.Write([]byte{0xFF, 0xF8, 0x01, 0x02})
	if err := os.WriteFile(flacPath, buf.Bytes(), 0644); err != nil {
		t.Fatal(err)
	}
	cover := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 'J', 'F', 'I', 'F', 0, 1, 1, 0, 0, 1, 0, 1, 0, 0}
	want := TrackMetadata{
		Title:      "七里香",
		Artist:     "周杰伦",
		Album:      "七里香",
		Lyrics:     "[00:02.00]窗外的麻雀在电线杆上多嘴",
		CoverBytes: cover,
	}
	if err := EmbedAndWriteCompanions(flacPath, want, true, true); err != nil {
		t.Fatalf("embed flac failed: %v", err)
	}
	got := ReadMetadata(flacPath)
	if got.Title != want.Title || got.Artist != want.Artist || got.Album != want.Album || got.Lyrics != want.Lyrics {
		t.Fatalf("flac tags mismatch: got=%+v want=%+v", got, want)
	}
	if !bytes.Equal(got.CoverBytes, cover) {
		t.Fatalf("flac cover mismatch")
	}
}
