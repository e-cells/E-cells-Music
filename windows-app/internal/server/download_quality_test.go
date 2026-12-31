package server

import (
	"reflect"
	"testing"
)

func TestDownloadQualityFallbackChains(t *testing.T) {
	cases := []struct {
		req  string
		want []string
	}{
		{"high", []string{"high", "flac", "320", "128"}},
		{"hires", []string{"high", "flac", "320", "128"}},
		{"flac", []string{"flac", "320", "128"}},
		{"320", []string{"320", "128"}},
		{"128", []string{"128"}},
		{"", []string{"high", "flac", "320", "128"}},
	}
	for _, tc := range cases {
		got := kugouDownloadQualityChain(tc.req)
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("kugouDownloadQualityChain(%q) = %v, want %v", tc.req, got, tc.want)
		}
	}

	neCases := []struct {
		req  string
		want []string
	}{
		{"high", []string{"hires", "lossless", "exhigh", "higher", "standard"}},
		{"flac", []string{"lossless", "exhigh", "higher", "standard"}},
		{"320", []string{"exhigh", "higher", "standard"}},
		{"128", []string{"standard"}},
	}
	for _, tc := range neCases {
		got := neteaseDownloadQualityChain(tc.req)
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("neteaseDownloadQualityChain(%q) = %v, want %v", tc.req, got, tc.want)
		}
	}
}
