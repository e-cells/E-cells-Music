package tagger

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf16"

	"ecellsmusic/internal/services"
)

// TrackMetadata holds tag information for reading or embedding.
type TrackMetadata struct {
	Title      string
	Artist     string
	Album      string
	Lyrics     string
	CoverBytes []byte
	CoverMIME  string
	DurationMs int64
}

// IsPNG checks standard PNG magic bytes.
func IsPNG(b []byte) bool {
	return len(b) >= 8 && b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G'
}

// FormatLyricsToLRC converts parsed LyricLine entries into standard LRC text.
func FormatLyricsToLRC(lines []services.LyricLine) string {
	if len(lines) == 0 {
		return ""
	}
	var sb strings.Builder
	for _, ln := range lines {
		ms := ln.TimeMs
		if ms < 0 {
			ms = 0
		}
		m := ms / 60000
		s := (ms % 60000) / 1000
		cs := (ms % 1000) / 10
		sb.WriteString(fmt.Sprintf("[%02d:%02d.%02d]%s\n", m, s, cs, ln.Text))
		if strings.TrimSpace(ln.Translation) != "" {
			sb.WriteString(fmt.Sprintf("[%02d:%02d.%02d]%s\n", m, s, cs, strings.TrimSpace(ln.Translation)))
		}
	}
	return sb.String()
}

// CompanionPaths returns candidate companion .lrc/.jpg/.png paths next to audioPath.
func CompanionPaths(audioPath string) []string {
	base := strings.TrimSuffix(audioPath, filepath.Ext(audioPath))
	return []string{base + ".lrc", base + ".jpg", base + ".png", base + ".jpeg"}
}

// EmbedAndWriteCompanions embeds metadata into MP3/FLAC atomically and writes companion .lrc/.jpg files.
func EmbedAndWriteCompanions(audioPath string, meta TrackMetadata, writeLrc, writeCover bool) error {
	if _, err := os.Stat(audioPath); err != nil {
		return err
	}
	base := strings.TrimSuffix(audioPath, filepath.Ext(audioPath))
	if writeLrc && strings.TrimSpace(meta.Lyrics) != "" {
		_ = os.WriteFile(base+".lrc", []byte(strings.TrimSpace(meta.Lyrics)), 0644)
	}
	if writeCover && len(meta.CoverBytes) > 0 {
		ext := ".jpg"
		if IsPNG(meta.CoverBytes) {
			ext = ".png"
		}
		_ = os.WriteFile(base+ext, meta.CoverBytes, 0644)
	}

	ext := strings.ToLower(filepath.Ext(audioPath))
	switch ext {
	case ".mp3":
		return embedMP3(audioPath, meta)
	case ".flac":
		return embedFLAC(audioPath, meta)
	default:
		return nil
	}
}

// ---- MP3 ID3v2.3 Writer ----

func encodeSynchsafe(v uint32) [4]byte {
	return [4]byte{
		byte((v >> 21) & 0x7F),
		byte((v >> 14) & 0x7F),
		byte((v >> 7) & 0x7F),
		byte(v & 0x7F),
	}
}

func decodeSynchsafe(b []byte) uint32 {
	return (uint32(b[0]&0x7F) << 21) | (uint32(b[1]&0x7F) << 14) | (uint32(b[2]&0x7F) << 7) | uint32(b[3]&0x7F)
}

func encodeUTF16LEWithBOM(s string) []byte {
	u16 := utf16.Encode([]rune(s))
	out := make([]byte, 2+len(u16)*2)
	out[0], out[1] = 0xFF, 0xFE
	for i, c := range u16 {
		binary.LittleEndian.PutUint16(out[2+i*2:4+i*2], c)
	}
	return out
}

func id3Frame(id string, payload []byte) []byte {
	var buf bytes.Buffer
	buf.WriteString(id)
	var sz [4]byte
	binary.BigEndian.PutUint32(sz[:], uint32(len(payload)))
	buf.Write(sz[:])
	buf.Write([]byte{0, 0}) // flags
	buf.Write(payload)
	return buf.Bytes()
}

func id3TextFrame(id, text string) []byte {
	if text == "" {
		return nil
	}
	var payload bytes.Buffer
	payload.WriteByte(0x01) // UTF-16 with BOM (best car/Win7 compatibility)
	payload.Write(encodeUTF16LEWithBOM(text))
	return id3Frame(id, payload.Bytes())
}

func id3USLTFrame(lyrics string) []byte {
	if strings.TrimSpace(lyrics) == "" {
		return nil
	}
	var payload bytes.Buffer
	payload.WriteByte(0x01) // UTF-16 with BOM
	payload.WriteString("chi")
	payload.Write([]byte{0xFF, 0xFE, 0x00, 0x00}) // empty descriptor
	payload.Write(encodeUTF16LEWithBOM(lyrics))
	return id3Frame("USLT", payload.Bytes())
}

func id3APICFrame(cover []byte) []byte {
	if len(cover) == 0 {
		return nil
	}
	mime := "image/jpeg"
	if IsPNG(cover) {
		mime = "image/png"
	}
	var payload bytes.Buffer
	payload.WriteByte(0x00) // ISO-8859-1 MIME
	payload.WriteString(mime)
	payload.WriteByte(0x00)
	payload.WriteByte(0x03) // Cover (front)
	payload.WriteByte(0x00) // empty description
	payload.Write(cover)
	return id3Frame("APIC", payload.Bytes())
}

func embedMP3(path string, meta TrackMetadata) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	audioStart := 0
	if len(raw) >= 10 && string(raw[:3]) == "ID3" {
		tagSize := int(decodeSynchsafe(raw[6:10]))
		hasFooter := raw[5]&0x10 != 0
		end := 10 + tagSize
		if hasFooter {
			end += 10
		}
		if end <= len(raw) {
			audioStart = end
		}
	}

	var frames bytes.Buffer
	frames.Write(id3TextFrame("TIT2", meta.Title))
	frames.Write(id3TextFrame("TPE1", meta.Artist))
	frames.Write(id3TextFrame("TALB", meta.Album))
	frames.Write(id3USLTFrame(meta.Lyrics))
	frames.Write(id3APICFrame(meta.CoverBytes))

	var out bytes.Buffer
	out.WriteString("ID3")
	out.Write([]byte{0x03, 0x00, 0x00}) // ID3v2.3.0
	ss := encodeSynchsafe(uint32(frames.Len()))
	out.Write(ss[:])
	out.Write(frames.Bytes())
	out.Write(raw[audioStart:])

	tmp := path + ".tagtmp"
	if err := os.WriteFile(tmp, out.Bytes(), 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// ---- FLAC Vorbis Comment + Picture Writer ----

func buildVorbisCommentBlock(meta TrackMetadata) []byte {
	vendor := "ECellsMusic-Go"
	var comments []string
	if meta.Title != "" {
		comments = append(comments, "TITLE="+meta.Title)
	}
	if meta.Artist != "" {
		comments = append(comments, "ARTIST="+meta.Artist)
	}
	if meta.Album != "" {
		comments = append(comments, "ALBUM="+meta.Album)
	}
	if strings.TrimSpace(meta.Lyrics) != "" {
		comments = append(comments, "LYRICS="+strings.TrimSpace(meta.Lyrics))
	}
	var buf bytes.Buffer
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(vendor)))
	buf.WriteString(vendor)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(comments)))
	for _, c := range comments {
		_ = binary.Write(&buf, binary.LittleEndian, uint32(len(c)))
		buf.WriteString(c)
	}
	return buf.Bytes()
}

func buildFlacPictureBlock(cover []byte) []byte {
	mime := "image/jpeg"
	if IsPNG(cover) {
		mime = "image/png"
	}
	var buf bytes.Buffer
	_ = binary.Write(&buf, binary.BigEndian, uint32(3)) // Front Cover
	_ = binary.Write(&buf, binary.BigEndian, uint32(len(mime)))
	buf.WriteString(mime)
	_ = binary.Write(&buf, binary.BigEndian, uint32(0)) // desc len
	_ = binary.Write(&buf, binary.BigEndian, uint32(0)) // width
	_ = binary.Write(&buf, binary.BigEndian, uint32(0)) // height
	_ = binary.Write(&buf, binary.BigEndian, uint32(0)) // depth
	_ = binary.Write(&buf, binary.BigEndian, uint32(0)) // colors
	_ = binary.Write(&buf, binary.BigEndian, uint32(len(cover)))
	buf.Write(cover)
	return buf.Bytes()
}

type flacMetaBlock struct {
	blockType byte
	data      []byte
}

func embedFLAC(path string, meta TrackMetadata) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if len(raw) < 4 || string(raw[:4]) != "fLaC" {
		return errors.New("not a FLAC file")
	}
	pos := 4
	var kept []flacMetaBlock
	for pos+4 <= len(raw) {
		hdr := raw[pos]
		isLast := (hdr & 0x80) != 0
		btype := hdr & 0x7F
		blen := int(raw[pos+1])<<16 | int(raw[pos+2])<<8 | int(raw[pos+3])
		pos += 4
		if pos+blen > len(raw) {
			return errors.New("corrupt FLAC metadata block")
		}
		// Replace VORBIS_COMMENT (4) and PICTURE (6); preserve STREAMINFO (0), SEEKTABLE (3), etc.
		if btype != 4 && btype != 6 {
			cp := make([]byte, blen)
			copy(cp, raw[pos:pos+blen])
			kept = append(kept, flacMetaBlock{blockType: btype, data: cp})
		}
		pos += blen
		if isLast {
			break
		}
	}
	audioFrames := raw[pos:]
	kept = append(kept, flacMetaBlock{blockType: 4, data: buildVorbisCommentBlock(meta)})
	if len(meta.CoverBytes) > 0 {
		pic := buildFlacPictureBlock(meta.CoverBytes)
		if len(pic) <= 0xFFFFFF {
			kept = append(kept, flacMetaBlock{blockType: 6, data: pic})
		}
	}

	var out bytes.Buffer
	out.WriteString("fLaC")
	for i, blk := range kept {
		if len(blk.data) > 0xFFFFFF {
			return errors.New("FLAC metadata block exceeds 24-bit size limit")
		}
		hdr := blk.blockType & 0x7F
		if i == len(kept)-1 {
			hdr |= 0x80
		}
		sz := len(blk.data)
		out.Write([]byte{hdr, byte(sz >> 16), byte(sz >> 8), byte(sz)})
		out.Write(blk.data)
	}
	out.Write(audioFrames)

	tmp := path + ".tagtmp"
	if err := os.WriteFile(tmp, out.Bytes(), 0644); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// ---- Metadata & Embedded Cover/Lyrics Reader ----

// ReadMetadata reads title/artist/album/lyrics/cover from MP3 ID3v2 or FLAC files (fast header read).
func ReadMetadata(path string) TrackMetadata {
	var meta TrackMetadata
	f, err := os.Open(path)
	if err != nil {
		return meta
	}
	defer f.Close()

	// Read up to 4MB of header for embedded artwork/tags
	buf := make([]byte, 4*1024*1024)
	n, _ := f.Read(buf)
	raw := buf[:n]

	if len(raw) >= 10 && string(raw[:3]) == "ID3" {
		parseID3v2(raw, &meta)
	} else if len(raw) >= 4 && string(raw[:4]) == "fLaC" {
		parseFLACMeta(raw, &meta)
	}
	if meta.Title == "" {
		base := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
		if parts := strings.SplitN(base, " - ", 2); len(parts) == 2 {
			meta.Artist = strings.TrimSpace(parts[0])
			meta.Title = strings.TrimSpace(parts[1])
		} else {
			meta.Title = base
		}
	}
	// Companion .lrc fallback
	if meta.Lyrics == "" {
		lrcPath := strings.TrimSuffix(path, filepath.Ext(path)) + ".lrc"
		if b, err := os.ReadFile(lrcPath); err == nil {
			meta.Lyrics = string(b)
		}
	}
	return meta
}

func decodeID3String(encoding byte, data []byte) string {
	switch encoding {
	case 0: // ISO-8859-1 / Latin1
		return strings.TrimRight(string(data), "\x00")
	case 3: // UTF-8
		return strings.TrimRight(string(data), "\x00")
	case 1, 2: // UTF-16
		le := false
		if encoding == 1 && len(data) >= 2 {
			if data[0] == 0xFF && data[1] == 0xFE {
				le = true
				data = data[2:]
			} else if data[0] == 0xFE && data[1] == 0xFF {
				le = false
				data = data[2:]
			}
		}
		if len(data)%2 == 1 {
			data = data[:len(data)-1]
		}
		u16 := make([]uint16, 0, len(data)/2)
		for i := 0; i+1 < len(data); i += 2 {
			var c uint16
			if le {
				c = binary.LittleEndian.Uint16(data[i : i+2])
			} else {
				c = binary.BigEndian.Uint16(data[i : i+2])
			}
			if c == 0 {
				break
			}
			u16 = append(u16, c)
		}
		return string(utf16.Decode(u16))
	default:
		return strings.TrimRight(string(data), "\x00")
	}
}

func parseID3v2(raw []byte, meta *TrackMetadata) {
	ver := raw[3]
	tagSize := int(decodeSynchsafe(raw[6:10]))
	end := 10 + tagSize
	if end > len(raw) {
		end = len(raw)
	}
	pos := 10
	for pos+10 <= end {
		id := string(raw[pos : pos+4])
		if id[0] == 0 {
			break
		}
		var fsize int
		if ver == 4 {
			fsize = int(decodeSynchsafe(raw[pos+4 : pos+8]))
		} else {
			fsize = int(binary.BigEndian.Uint32(raw[pos+4 : pos+8]))
		}
		pos += 10
		if fsize <= 0 || pos+fsize > end {
			break
		}
		payload := raw[pos : pos+fsize]
		pos += fsize
		switch id {
		case "TIT2":
			if len(payload) > 1 {
				meta.Title = decodeID3String(payload[0], payload[1:])
			}
		case "TPE1":
			if len(payload) > 1 {
				meta.Artist = decodeID3String(payload[0], payload[1:])
			}
		case "TALB":
			if len(payload) > 1 {
				meta.Album = decodeID3String(payload[0], payload[1:])
			}
		case "USLT":
			if len(payload) > 5 {
				enc := payload[0]
				rest := payload[4:]
				if enc == 1 || enc == 2 {
					for i := 0; i+1 < len(rest); i += 2 {
						if rest[i] == 0 && rest[i+1] == 0 {
							rest = rest[i+2:]
							break
						}
					}
				} else {
					if idx := bytes.IndexByte(rest, 0); idx >= 0 {
						rest = rest[idx+1:]
					}
				}
				meta.Lyrics = decodeID3String(enc, rest)
			}
		case "APIC":
			if len(payload) > 4 && len(meta.CoverBytes) == 0 {
				enc := payload[0]
				rest := payload[1:]
				z := bytes.IndexByte(rest, 0)
				if z < 0 || z+2 >= len(rest) {
					continue
				}
				meta.CoverMIME = string(rest[:z])
				rest = rest[z+2:] // skip null + pic type
				if enc == 1 || enc == 2 {
					for i := 0; i+1 < len(rest); i += 2 {
						if rest[i] == 0 && rest[i+1] == 0 {
							rest = rest[i+2:]
							break
						}
					}
				} else if dz := bytes.IndexByte(rest, 0); dz >= 0 {
					rest = rest[dz+1:]
				}
				if len(rest) > 16 {
					meta.CoverBytes = append([]byte(nil), rest...)
				}
			}
		}
	}
}

func parseFLACMeta(raw []byte, meta *TrackMetadata) {
	pos := 4
	for pos+4 <= len(raw) {
		hdr := raw[pos]
		isLast := (hdr & 0x80) != 0
		btype := hdr & 0x7F
		blen := int(raw[pos+1])<<16 | int(raw[pos+2])<<8 | int(raw[pos+3])
		pos += 4
		if pos+blen > len(raw) {
			break
		}
		blk := raw[pos : pos+blen]
		pos += blen
		switch btype {
		case 0: // STREAMINFO -> duration
			if len(blk) >= 18 {
				sr := (uint32(blk[10]) << 12) | (uint32(blk[11]) << 4) | (uint32(blk[12]) >> 4)
				total := (uint64(blk[13]&0x0F) << 32) | uint64(binary.BigEndian.Uint32(blk[14:18]))
				if sr > 0 && total > 0 {
					meta.DurationMs = int64(total) * 1000 / int64(sr)
				}
			}
		case 4: // VORBIS_COMMENT
			if len(blk) < 8 {
				continue
			}
			vlen := int(binary.LittleEndian.Uint32(blk[:4]))
			off := 4 + vlen
			if off+4 > len(blk) {
				continue
			}
			cnt := int(binary.LittleEndian.Uint32(blk[off : off+4]))
			off += 4
			for i := 0; i < cnt && off+4 <= len(blk); i++ {
				clen := int(binary.LittleEndian.Uint32(blk[off : off+4]))
				off += 4
				if off+clen > len(blk) {
					break
				}
				entry := string(blk[off : off+clen])
				off += clen
				if eq := strings.IndexByte(entry, '='); eq > 0 {
					k := strings.ToUpper(entry[:eq])
					v := entry[eq+1:]
					switch k {
					case "TITLE":
						meta.Title = v
					case "ARTIST":
						meta.Artist = v
					case "ALBUM":
						meta.Album = v
					case "LYRICS", "UNSYNCEDLYRICS":
						meta.Lyrics = v
					}
				}
			}
		case 6: // PICTURE
			if len(blk) >= 32 && len(meta.CoverBytes) == 0 {
				off := 4
				mlen := int(binary.BigEndian.Uint32(blk[off : off+4]))
				off += 4
				if off+mlen+4 > len(blk) {
					continue
				}
				meta.CoverMIME = string(blk[off : off+mlen])
				off += mlen
				dlen := int(binary.BigEndian.Uint32(blk[off : off+4]))
				off += 4 + dlen + 16
				if off+4 > len(blk) {
					continue
				}
				plen := int(binary.BigEndian.Uint32(blk[off : off+4]))
				off += 4
				if off+plen <= len(blk) {
					meta.CoverBytes = append([]byte(nil), blk[off:off+plen]...)
				}
			}
		}
		if isLast {
			break
		}
	}
}
