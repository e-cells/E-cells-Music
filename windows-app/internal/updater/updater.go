package updater

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"ecellsmusic/internal/config"
)

type UpdateInfo struct {
	CurrentVersion string `json:"currentVersion"`
	LatestVersion  string `json:"latestVersion"`
	HasUpdate      bool   `json:"hasUpdate"`
	ReleaseNotes   string `json:"releaseNotes"`
	ReleaseURL     string `json:"releaseUrl"`
	DownloadURL    string `json:"downloadUrl"`
	AssetName      string `json:"assetName"`
	Arch           string `json:"arch"`
}

func semverToCode(v string) int {
	v = strings.TrimPrefix(strings.TrimSpace(v), "v")
	if idx := strings.IndexAny(v, "-+"); idx >= 0 {
		v = v[:idx]
	}
	parts := strings.Split(v, ".")
	var maj, min, pat int
	if len(parts) > 0 {
		maj, _ = strconv.Atoi(parts[0])
	}
	if len(parts) > 1 {
		min, _ = strconv.Atoi(parts[1])
	}
	if len(parts) > 2 {
		pat, _ = strconv.Atoi(parts[2])
	}
	return maj*1000000 + min*1000 + pat
}

// CheckForUpdate queries GitHub Releases with 3-tier fallback (API -> Atom -> /releases/latest redirect).
func CheckForUpdate(ctx context.Context) (*UpdateInfo, error) {
	arch := config.ArchLabel()
	info := &UpdateInfo{
		CurrentVersion: config.AppVersion,
		LatestVersion:  config.AppVersion,
		ReleaseURL:     config.GitHubReleasesLatest,
		Arch:           arch,
	}
	client := &http.Client{Timeout: 12 * time.Second}

	// Tier 1: GitHub Releases JSON API
	if res, ok := checkViaAPI(ctx, client, arch); ok {
		return res, nil
	}
	// Tier 2: GitHub Atom feed
	if res, ok := checkViaAtom(ctx, client, arch); ok {
		return res, nil
	}
	// Tier 3: /releases/latest 302 Location probe
	if res, ok := checkViaRedirect(ctx, client, arch); ok {
		return res, nil
	}
	return info, fmt.Errorf("检查更新暂时不可用，请稍后重试")
}

func checkViaAPI(ctx context.Context, client *http.Client, arch string) (*UpdateInfo, bool) {
	req, err := http.NewRequestWithContext(ctx, "GET", config.GitHubReleasesListURL, nil)
	if err != nil {
		return nil, false
	}
	req.Header.Set("User-Agent", config.GitHubUpdateUA)
	req.Header.Set("Accept", "application/vnd.github+json")
	resp, err := client.Do(req)
	if err != nil {
		return nil, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, false
	}
	var releases []struct {
		TagName    string `json:"tag_name"`
		Body       string `json:"body"`
		HTMLURL    string `json:"html_url"`
		Draft      bool   `json:"draft"`
		Prerelease bool   `json:"prerelease"`
		Assets     []struct {
			Name               string `json:"name"`
			BrowserDownloadURL string `json:"browser_download_url"`
		} `json:"assets"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&releases); err != nil || len(releases) == 0 {
		return nil, false
	}
	for _, r := range releases {
		if r.Draft || r.Prerelease {
			continue
		}
		info := &UpdateInfo{
			CurrentVersion: config.AppVersion,
			LatestVersion:  strings.TrimPrefix(r.TagName, "v"),
			HasUpdate:      semverToCode(r.TagName) > config.AppVersionCode,
			ReleaseNotes:   r.Body,
			ReleaseURL:     r.HTMLURL,
			Arch:           arch,
		}
		for _, a := range r.Assets {
			lower := strings.ToLower(a.Name)
			if strings.Contains(lower, "windows") && strings.Contains(lower, arch) {
				info.DownloadURL = a.BrowserDownloadURL
				info.AssetName = a.Name
				break
			}
		}
		return info, true
	}
	return nil, false
}

func checkViaAtom(ctx context.Context, client *http.Client, arch string) (*UpdateInfo, bool) {
	req, err := http.NewRequestWithContext(ctx, "GET", config.GitHubReleasesAtomURL, nil)
	if err != nil {
		return nil, false
	}
	req.Header.Set("User-Agent", config.GitHubUpdateUA)
	resp, err := client.Do(req)
	if err != nil {
		return nil, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, false
	}
	var feed struct {
		Entries []struct {
			Title   string `xml:"title"`
			Content string `xml:"content"`
			Link    struct {
				Href string `xml:"href,attr"`
			} `xml:"link"`
		} `xml:"entry"`
	}
	if err := xml.NewDecoder(resp.Body).Decode(&feed); err != nil || len(feed.Entries) == 0 {
		return nil, false
	}
	e := feed.Entries[0]
	ver := strings.TrimPrefix(strings.TrimSpace(e.Title), "v")
	return &UpdateInfo{
		CurrentVersion: config.AppVersion,
		LatestVersion:  ver,
		HasUpdate:      semverToCode(ver) > config.AppVersionCode,
		ReleaseNotes:   e.Content,
		ReleaseURL:     e.Link.Href,
		Arch:           arch,
	}, true
}

func checkViaRedirect(ctx context.Context, client *http.Client, arch string) (*UpdateInfo, bool) {
	noRedir := &http.Client{
		Transport: client.Transport,
		Timeout:   10 * time.Second,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	req, err := http.NewRequestWithContext(ctx, "GET", config.GitHubReleasesLatest, nil)
	if err != nil {
		return nil, false
	}
	req.Header.Set("User-Agent", config.GitHubUpdateUA)
	resp, err := noRedir.Do(req)
	if err != nil {
		return nil, false
	}
	_ = resp.Body.Close()
	loc := resp.Header.Get("Location")
	if idx := strings.LastIndex(loc, "/tag/"); idx >= 0 {
		tag := strings.TrimPrefix(loc[idx+5:], "v")
		return &UpdateInfo{
			CurrentVersion: config.AppVersion,
			LatestVersion:  tag,
			HasUpdate:      semverToCode(tag) > config.AppVersionCode,
			ReleaseURL:     loc,
			Arch:           arch,
		}, true
	}
	return nil, false
}

// VerifyFileSHA256 verifies downloaded release asset integrity.
func VerifyFileSHA256(filePath, expectedHex string) (bool, error) {
	f, err := os.Open(filePath)
	if err != nil {
		return false, err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return false, err
	}
	got := hex.EncodeToString(h.Sum(nil))
	return strings.EqualFold(got, strings.TrimSpace(expectedHex)), nil
}
