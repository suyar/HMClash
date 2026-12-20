package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const historyFolder = "harmony-usage"

type usageRPC func(string, any) (json.RawMessage, bool)

type usageStore struct {
	sync.Mutex
	directory string
	enabled   bool
	closed    bool
	call      usageRPC
	stop      chan struct{}
}

func newUsageStore(home string, call usageRPC) *usageStore {
	return &usageStore{directory: filepath.Join(home, historyFolder), call: call, stop: make(chan struct{})}
}

func (u *usageStore) run() {
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	for {
		select {
		case <-tick.C:
			u.command("flush")
		case <-u.stop:
			return
		}
	}
}

func (u *usageStore) command(action string) bool {
	u.Lock()
	defer u.Unlock()
	if u.closed {
		return false
	}
	switch action {
	case "on":
		if u.enabled {
			return true
		}
		u.enabled = true
		return u.take()
	case "flush":
		return !u.enabled || u.take()
	case "off", "clear":
		ok := true
		if u.enabled && action == "off" {
			ok = u.take()
		}
		u.enabled = false
		_, stopped := u.call("usage.stop", map[string]any{})
		if action == "clear" && os.RemoveAll(u.directory) != nil {
			return false
		}
		return ok && stopped
	}
	return false
}

func (u *usageStore) close() {
	u.Lock()
	defer u.Unlock()
	if u.closed {
		return
	}
	u.closed = true
	close(u.stop)
	if u.enabled {
		u.take()
	}
}

// Ack only complete, atomically published batches. A retry of an unacknowledged ID reuses its file.
func (u *usageStore) take() bool {
	raw, ok := u.call("usage.take", map[string]any{})
	var batch struct {
		ID      *int64            `json:"id"`
		Entries []json.RawMessage `json:"entries"`
	}
	if !ok || json.Unmarshal(raw, &batch) != nil || batch.ID == nil {
		return false
	}
	id := *batch.ID
	if id == 0 {
		return true
	}
	if id < 0 || batch.Entries == nil {
		return false
	}
	if err := os.MkdirAll(u.directory, 0700); err != nil {
		return false
	}
	files, err := os.ReadDir(u.directory)
	if err != nil {
		return false
	}
	suffix := fmt.Sprintf("-%d.json", id)
	count := 0
	seen := false
	for _, f := range files {
		if strings.HasSuffix(f.Name(), ".json") {
			count++
		}
		if strings.HasSuffix(f.Name(), suffix) {
			seen = true
		}
	}
	if !seen {
		if count >= 512 {
			return false
		}
		name := filepath.Join(u.directory, fmt.Sprintf("%019d%s", time.Now().UnixNano(), suffix))
		temp := filepath.Join(u.directory, ".writing")
		if os.WriteFile(temp, raw, 0600) != nil || os.Rename(temp, name) != nil {
			return false
		}
	}
	_, ok = u.call("usage.ack", map[string]any{"id": id})
	return ok
}
