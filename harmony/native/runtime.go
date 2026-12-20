package main

import (
	"encoding/json"
	"sync"
	"time"
)

type tunnelSnapshot struct {
	Host      int64           `json:"host"`
	Tunnel    int64           `json:"tunnel"`
	Revision  uint64          `json:"revision"`
	Operation uint32          `json:"operation"`
	Options   json.RawMessage `json:"options,omitempty"`
	Failure   string          `json:"failure,omitempty"`
	OK        bool            `json:"ok"`
}

type tunnelChange struct {
	id       uint32
	mount    bool
	options  json.RawMessage
	expired  bool
	rollback bool
	done     chan bool
}

type tunnelRuntime struct {
	sync.Mutex
	state   tunnelSnapshot
	current *tunnelChange
}

func (r *tunnelRuntime) reset(host int64) {
	r.Lock()
	defer r.Unlock()
	if r.current != nil {
		r.current.done <- false
	}
	r.state = tunnelSnapshot{Host: host}
	r.current = nil
}

func (r *tunnelRuntime) snapshot(ok bool) []byte {
	r.Lock()
	s := r.state
	r.Unlock()
	s.OK = ok
	data, _ := json.Marshal(s)
	return data
}

func (r *tunnelRuntime) begin(id uint32, payload string) *tunnelChange {
	r.Lock()
	defer r.Unlock()
	if id == 0 || r.current != nil {
		return nil
	}
	op := &tunnelChange{id: id, mount: payload != "", done: make(chan bool, 1)}
	if op.mount {
		var request struct {
			VPN       json.RawMessage
			Requested json.RawMessage
		}
		if json.Unmarshal([]byte(payload), &request) != nil || len(request.VPN) == 0 {
			return nil
		}
		op.options = request.Requested
		if len(op.options) == 0 {
			op.options = request.VPN
		}
	}
	r.current = op
	r.state.Operation = id
	r.state.Revision++
	r.state.Failure = ""
	return op
}

func (r *tunnelRuntime) expire(op *tunnelChange) bool {
	r.Lock()
	defer r.Unlock()
	if r.current != op {
		return <-op.done
	}
	op.expired = true
	r.state.Revision++
	r.state.Failure = "timeout"
	return false
}

// A late mount must be unwound by the extension before another command can own the interface.
func (r *tunnelRuntime) finish(id uint32, ok, mounted bool, failure string) bool {
	r.Lock()
	defer r.Unlock()
	op := r.current
	if op == nil || op.id != id {
		return true
	}
	if op.expired && op.mount && mounted && r.state.Tunnel == 0 && !op.rollback {
		op.rollback = true
		return false
	}
	if !mounted {
		r.state.Tunnel = 0
		r.state.Options = nil
	} else if r.state.Tunnel == 0 && op.mount {
		r.state.Tunnel = time.Now().UnixMilli()
		r.state.Options = op.options
	}
	if !ok && !op.expired {
		r.state.Failure = failure
	}
	r.state.Operation = 0
	r.state.Revision++
	r.current = nil
	op.done <- ok && !op.expired
	return true
}

func (r *tunnelRuntime) mounted() bool {
	r.Lock()
	defer r.Unlock()
	return r.state.Tunnel != 0
}
