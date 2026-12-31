package kugou

import (
	"encoding/json"
	"os"
	"path/filepath"
)

// Session represents device identity and authenticated user state.
type Session struct {
	UserID      string `json:"userid"`
	Token       string `json:"token"`
	VipType     string `json:"vip_type"`
	VipToken    string `json:"vip_token"`
	DFID        string `json:"dfid"`
	Mid         string `json:"mid"`
	UUID        string `json:"uuid"`
	InstallDev  string `json:"install_dev"`
	InstallMac  string `json:"install_mac"`
	InstallGUID string `json:"install_guid"`
	T1          string `json:"t1"`
}

// DefaultSession creates an anonymous KuGou session.
func DefaultSession() Session {
	return Session{
		UserID:  "0",
		VipType: "0",
		DFID:    "-",
		Mid:     "-",
		UUID:    "-",
	}
}

// IsLoggedIn returns true when userid != "0" and token is non-empty.
func (s Session) IsLoggedIn() bool {
	return s.UserID != "" && s.UserID != "0" && s.Token != ""
}

// DeriveDeviceIdentity derives (mid, uuid) from dfid.
func DeriveDeviceIdentity(dfid string) (string, string) {
	mid := CalcNewMid(dfid)
	uuid := MD5Str(dfid + mid)
	return mid, uuid
}

// Normalize fills missing device fingerprints and normalizes defaults.
func (s *Session) Normalize() {
	if s.UserID == "" {
		s.UserID = "0"
	}
	if s.VipType == "" {
		s.VipType = "0"
	}
	if s.InstallGUID == "" {
		s.InstallGUID = RandomHex32()
	}
	if s.InstallMac == "" {
		s.InstallMac = RandomHex32()
	}
	if s.InstallDev == "" {
		s.InstallDev = RandomString(16)
	}
	if s.Mid == "" || s.Mid == "-" || len(s.Mid) < 30 {
		s.Mid = CalcNewMid(s.InstallGUID)
	}
	if s.DFID == "" {
		s.DFID = "-"
	}
	if s.DFID == "-" {
		s.UUID = "-"
	}
}

// UpdateAuth stores login credentials into the session.
func (s *Session) UpdateAuth(userid, token, vipType, vipToken, t1 string) {
	s.UserID = userid
	s.Token = token
	if vipType != "" {
		s.VipType = vipType
	}
	if vipToken != "" {
		s.VipToken = vipToken
	}
	if t1 != "" {
		s.T1 = t1
	}
}

// Logout clears auth fields while preserving device fingerprints.
func (s *Session) Logout() {
	s.UserID = "0"
	s.Token = ""
	s.VipType = "0"
	s.VipToken = ""
	s.T1 = ""
	s.DFID = "-"
}

// SessionStore persists Session to disk atomically.
type SessionStore struct {
	path string
}

func NewSessionStore(dataDir string) *SessionStore {
	return &SessionStore{path: filepath.Join(dataDir, "kugou_session.json")}
}

func (st *SessionStore) Load() Session {
	s := DefaultSession()
	raw, err := os.ReadFile(st.path)
	if err == nil {
		_ = json.Unmarshal(raw, &s)
	}
	s.Normalize()
	return s
}

func (st *SessionStore) Save(s Session) error {
	raw, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	tmp := st.path + ".tmp"
	if err := os.WriteFile(tmp, raw, 0600); err != nil {
		return err
	}
	return os.Rename(tmp, st.path)
}
