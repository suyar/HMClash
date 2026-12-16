package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"time"
)

var bundlePattern = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$`)

type appEntry struct {
	UID       int    `json:"uid"`
	Bundle    string `json:"bundle"`
	CheckedAt int64  `json:"checkedAt"`
}

type appCatalog map[int]appEntry

func readCatalog(home string) (appCatalog, bool) {
	path := filepath.Join(home, "hm-apps-v1.json")
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return nil, true
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > 2<<20 {
		return nil, false
	}
	var entries []appEntry
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &entries) != nil {
		return nil, false
	}
	result := make(appCatalog)
	for _, app := range entries {
		if app.UID <= 0 || app.UID > 2147483647 || len(app.Bundle) > 128 || !bundlePattern.MatchString(app.Bundle) {
			return nil, false
		}
		if _, ok := result[app.UID]; ok {
			result[app.UID] = appEntry{}
		} else {
			result[app.UID] = app
		}
	}
	return result, true
}

func (catalog appCatalog) resolve(uid int, systemName string) string {
	if systemName != "" {
		return systemName
	}
	entry, ok := catalog[uid]
	if !ok || entry.CheckedAt <= 0 {
		return ""
	}
	age := time.Now().Unix() - entry.CheckedAt
	if age < 0 || age >= 7*24*60*60 {
		return ""
	}
	return entry.Bundle
}
