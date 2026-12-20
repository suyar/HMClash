package main

import (
	"encoding/json"
	"os"
	"testing"
)

func TestTunnelCommandOwnership(t *testing.T) {
	var r tunnelRuntime
	r.reset(10)
	op := r.begin(1, `{"vpn":{"routes":["dns"]},"requested":{"routes":[]}}`)
	if op == nil || r.begin(2, "") != nil {
		t.Fatal("concurrent operation admitted")
	}
	if r.expire(op) || r.finish(1, true, true, "") {
		t.Fatal("expired mount was accepted")
	}
	if !r.finish(1, false, false, "timeout") || r.mounted() {
		t.Fatal("rollback failed")
	}
	next := r.begin(3, `{"vpn":{"enable":true}}`)
	r.finish(3, true, true, "")
	r.finish(1, true, false, "")
	var s tunnelSnapshot
	if !r.mounted() || json.Unmarshal(r.snapshot(true), &s) != nil || s.Operation != 0 || s.Tunnel <= 0 || string(s.Options) != `{"enable":true}` {
		t.Fatal("late completion replaced new tunnel")
	}
	if !r.expire(next) {
		t.Fatal("committed operation lost race with timer")
	}
	stop := r.begin(4, "")
	r.finish(4, false, true, "stop")
	if <-stop.done || !r.mounted() {
		t.Fatal("failed stop cleared state")
	}
	r.reset(11)
	if r.mounted() || r.state.Options != nil {
		t.Fatal("state crossed host boundary")
	}
}

func TestHistoryCommitAndRedelivery(t *testing.T) {
	acks := 0
	takes := 0
	var store *usageStore
	store = newUsageStore(t.TempDir(), func(method string, _ any) (json.RawMessage, bool) {
		switch method {
		case "usage.take":
			takes++
			if takes == 1 {
				return json.RawMessage(`{"id":0,"entries":[]}`), true
			}
			return json.RawMessage(`{"id":44,"entries":[]}`), true
		case "usage.ack":
			files, err := os.ReadDir(store.directory)
			if err != nil || len(files) != 1 {
				t.Fatal("ack without durable batch")
			}
			acks++
			return nil, acks > 1
		}
		return nil, method == "usage.stop"
	})
	defer store.close()
	if !store.command("flush") || takes != 0 {
		t.Fatal("started without consent")
	}
	if !store.command("on") || store.command("flush") || !store.command("flush") || acks != 2 {
		t.Fatal("missing retry")
	}
	if !store.command("clear") || !store.command("flush") || takes != 3 {
		t.Fatal("clear did not stop")
	}
	if _, err := os.Stat(store.directory); !os.IsNotExist(err) {
		t.Fatal("private queue left behind")
	}
}

func TestTunnelExpiryRace(t *testing.T) {
	for id := uint32(1); id <= 128; id++ {
		var r tunnelRuntime
		r.reset(10)
		op := r.begin(id, `{"vpn":{"enable":true}}`)
		expired := make(chan bool, 1)
		go func() { expired <- r.expire(op) }()
		accepted := r.finish(id, true, true, "")
		if !accepted {
			r.finish(id, false, false, "timeout")
		}
		if accepted != <-expired || accepted != r.mounted() {
			t.Fatal("timer and extension disagree")
		}
	}
}

func TestHistoryWriteFailureDoesNotAck(t *testing.T) {
	acks := 0
	store := newUsageStore(t.TempDir(), func(method string, _ any) (json.RawMessage, bool) {
		if method == "usage.ack" {
			acks++
		}
		return json.RawMessage(`{"id":1,"entries":[]}`), true
	})
	if err := os.WriteFile(store.directory, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if store.command("on") || acks != 0 {
		t.Fatal("acknowledged a batch without storage")
	}
	if err := os.Remove(store.directory); err != nil {
		t.Fatal(err)
	}
	if !store.command("flush") || acks != 1 {
		t.Fatal("batch was not retried after restoration")
	}
	store.command("clear")
	store.close()
}
