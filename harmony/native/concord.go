//go:build ohos && cgo

package main

/*
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <hilog/log.h>
extern int concord_start(void*, void*);
extern uint64_t concord_open_callback(bool (*)(void*,uint8_t*,size_t), void*, void*);
extern int concord_send(uint64_t,uint8_t*,size_t);
extern void concord_close(uint64_t);
extern uint64_t concord_adopt_fd(int);
extern int concord_set_platform_host(const void*);
extern bool HMDeliver(void*,uint8_t*,size_t);
extern bool HMProtect(void*,int);
extern int HMUid(void*,int,char*,char*);
extern size_t HMPackage(void*,int,uint8_t*,size_t);
static uint64_t openCallback(uintptr_t id) {
 return concord_open_callback(HMDeliver,(void*)id,NULL);
}
static int setHost(void) {
 struct {
    void *context;
    bool (*protect)(void*,int);
    int (*uid)(void*,int,char*,char*);
    size_t (*package)(void*,int,uint8_t*,size_t);
    void *release;
 } host = {NULL,HMProtect,HMUid,HMPackage,NULL};
 return concord_set_platform_host(&host);
}
static void reportRoute(int direct) {
 OH_LOG_Print(LOG_APP, LOG_INFO, 0, "HMClash", "Probe route %{public}s", direct ? "DIRECT" : "REJECT");
}
static void reportStage(char *method, int code) {
 OH_LOG_Print(LOG_APP,LOG_ERROR,0,"HMClash","Concord %{public}s failed %{public}d",method,code);
}
*/
import "C"

import (
	"encoding/json"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"
)

var currentOwner atomic.Pointer[protectedProcess]

//export HMProtect
func HMProtect(_ unsafe.Pointer, fd C.int) C.bool {
	owner := currentOwner.Load()
	return C.bool(owner != nil && owner.Protect(int(fd)))
}

//export HMUid
func HMUid(_ unsafe.Pointer, protocol C.int, source, target *C.char) C.int {
	if owner := currentOwner.Load(); owner != nil {
		return C.int(owner.ResolveUid(int(protocol), C.GoString(source), C.GoString(target)))
	}
	return -1
}

//export HMPackage
func HMPackage(_ unsafe.Pointer, uid C.int, buf *C.uint8_t, capacity C.size_t) C.size_t {
	if owner := currentOwner.Load(); owner != nil {
		name := owner.ResolvePackage(int(uid))
		if len(name) <= int(capacity) {
			copy(unsafe.Slice((*byte)(unsafe.Pointer(buf)), len(name)), name)
		}
		return C.size_t(len(name))
	}
	return 0
}

var receivers sync.Map
var nextReceiver atomic.Uint64

//export HMDeliver
func HMDeliver(context unsafe.Pointer, data *C.uint8_t, length C.size_t) C.bool {
	f, ok := receivers.Load(uintptr(context))
	if ok {
		f.(func([]byte))(C.GoBytes(unsafe.Pointer(data), C.int(length)))
	}
	return C.bool(ok)
}

type session struct {
	id       C.uint64_t
	receiver uintptr
}

func startConcord() bool { return C.concord_start(nil, nil) == 0 }

func openSession(deliver func([]byte)) *session {
	key := uintptr(nextReceiver.Add(1))
	receivers.Store(key, deliver)
	id := C.openCallback(C.uintptr_t(key))
	if id == 0 {
		receivers.Delete(key)
		return nil
	}
	return &session{id, key}
}

func closeSession(s *session) {
	receivers.Delete(s.receiver)
	C.concord_close(s.id)
}

func sendFrame(s *session, data []byte) bool {
	return C.concord_send(s.id, (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data))), C.size_t(len(data))) != 0
}

type object = map[string]any
type response struct {
	ID     int
	Result json.RawMessage
	Error  *struct{ Code int }
	Params struct {
		Sub  int
		Data json.RawMessage
	}
}

type control struct {
	*session
	sequence      int
	watching      bool
	networkID     atomic.Int64
	replies       chan response
	rates         [2]atomic.Pointer[string]
	subscriptions sync.Map
}

var engine atomic.Pointer[control]
var historySession *session

func startHistory(home string) *usageStore {
	c := &control{replies: make(chan response, 4)}
	c.session = openSession(c.receive)
	if c.session == nil {
		return nil
	}
	if _, ok := c.call("core.hello", object{"protocol": object{"min": 1, "max": 1}, "client": object{"name": "hmclash", "version": "1"}}); !ok {
		closeSession(c.session)
		return nil
	}
	historySession = c.session
	store := newUsageStore(home, c.call)
	go store.run()
	return store
}

func (c *control) sample(index int, raw json.RawMessage) {
	if len(raw) > 0 && raw[0] == '[' {
		var batch []json.RawMessage
		if json.Unmarshal(raw, &batch) != nil || len(batch) == 0 {
			return
		}
		raw = batch[len(batch)-1]
	}
	var v struct {
		Up   int64 `json:"up"`
		Down int64 `json:"down"`
	}
	if json.Unmarshal(raw, &v) == nil {
		b, _ := json.Marshal(v)
		value := string(b)
		c.rates[index].Store(&value)
	}
}

func (c *control) receive(data []byte) {
	var r response
	if json.Unmarshal(data, &r) != nil {
		return
	}
	if r.ID < 0 {
		if r.Error != nil {
			reportFailure("network.update", r.Error.Code)
		}
		return
	}
	if r.ID > 0 {
		select {
		case c.replies <- r:
		default:
		}
	} else if r.Params.Sub != 0 {
		if index, ok := c.subscriptions.Load(r.Params.Sub); ok {
			if index == "probe" {
				for _, policy := range probeRoutes(r.Params.Data) {
					C.reportRoute(C.int(policy))
				}
			} else {
				c.sample(index.(int), r.Params.Data)
			}
		}
		c.notify("$/credit", object{"sub": r.Params.Sub, "n": 1})
	}
}

func (c *control) notify(method string, params object) {
	b, _ := json.Marshal(object{"jsonrpc": "2.0", "method": method, "params": params})
	sendFrame(c.session, b)
}

func (c *control) call(method string, params any) (json.RawMessage, bool) {
	c.sequence++
	b, err := json.Marshal(object{"jsonrpc": "2.0", "method": method, "id": c.sequence, "params": params})
	code := -1
	if err == nil && sendFrame(c.session, b) {
		timer := time.NewTimer(15 * time.Second)
		defer timer.Stop()
	wait:
		for {
			select {
			case r := <-c.replies:
				if r.ID != c.sequence {
					continue
				}
				if r.Error == nil {
					return r.Result, true
				}
				code = r.Error.Code
				break wait
			case <-timer.C:
				code = -2
				break wait
			}
		}
	}
	reportFailure(method, code)
	return nil, false
}

func reportFailure(method string, code int) {
	name := C.CString(method)
	C.reportStage(name, C.int(code))
	C.free(unsafe.Pointer(name))
}

func currentTraffic(proxy bool) string {
	if c := engine.Load(); c != nil {
		i := 0
		if proxy {
			i = 1
		}
		if value := c.rates[i].Load(); value != nil {
			return *value
		}
	}
	return `{"up":0,"down":0}`
}

func network(addresses string, changed bool) object {
	servers := []string{}
	if dns := physicalResolvers(addresses); dns != "" {
		servers = strings.Split(dns, ",")
	}
	return object{"dnsServers": servers, "interfaceChanged": changed}
}

func updateNetwork(addresses string, changed bool) {
	if c := engine.Load(); c != nil {
		// Concord ignores notifications other than credit and cancellation.
		data, err := json.Marshal(object{"jsonrpc": "2.0", "id": -c.networkID.Add(1), "method": "network.update", "params": network(addresses, changed)})
		if err != nil || !sendFrame(c.session, data) {
			reportFailure("network.update", -1)
		}
	}
}

func startEngine(owner *protectedProcess, opts tunnelOptions) bool {
	if !startConcord() {
		return false
	}
	currentOwner.Store(owner)
	c := &control{replies: make(chan response, 4)}
	c.session = openSession(c.receive)
	if c.session == nil {
		return false
	}
	engine.Store(c)
	steps := []struct {
		method string
		params any
	}{
		{"core.hello", object{"protocol": object{"min": 1, "max": 1}, "client": object{"name": "hmclash", "version": "1"}}},
		{"core.init", object{"home": opts.Home, "sdkInt": opts.Version}},
		{"network.update", network(opts.Resolvers, false)},
	}
	for _, step := range steps {
		if _, ok := c.call(step.method, step.params); !ok || phase.Load() != 1 {
			return false
		}
	}
	return true
}

func mountTunnel(c *control, fd *int, opts tunnelOptions) bool {
	if opts.PhysicalNet <= 0 || C.setHost() != 0 {
		return false
	}
	physicalNet.Store(int32(opts.PhysicalNet))
	updateNetwork(opts.Resolvers, true)
	var options struct {
		Mtu        int
		Controller string `json:"congestion-controller"`
	}
	if json.Unmarshal(opts.Options, &options) != nil {
		return false
	}
	handle := C.concord_adopt_fd(C.int(*fd))
	*fd = -1
	if handle == 0 {
		return false
	}
	tun := object{"source": object{"kind": "inherited", "handle": uint64(handle)}, "mtu": options.Mtu, "address": strings.Split(opts.Address, ","), "dns": strings.Split(opts.DNS, ",")}
	if options.Controller != "" {
		tun["congestionController"] = options.Controller
	}
	if _, ok := c.call("tun.start", tun); !ok {
		return false
	}
	if c.watching {
		return true
	}
	if opts.TrafficTest {
		r, ok := c.call("log.watch", object{"level": "info", "credit": 4})
		var stream struct{ Sub int }
		if !ok || json.Unmarshal(r, &stream) != nil || stream.Sub == 0 {
			return false
		}
		c.subscriptions.Store(stream.Sub, "probe")
	}
	c.watching = true
	for i := range c.rates {
		r, ok := c.call("traffic.watch", object{"intervalMs": 1000, "onlyProxy": i == 1, "changesOnly": true, "credit": 4})
		var stream struct {
			Sub      int
			Snapshot json.RawMessage
		}
		if ok && json.Unmarshal(r, &stream) == nil {
			c.subscriptions.Store(stream.Sub, i)
			c.sample(i, stream.Snapshot)
		}
	}
	return true
}

func unmountTunnel(c *control) bool {
	_, ok := c.call("tun.stop", object{})
	if ok {
		C.concord_set_platform_host(nil)
	}
	return ok
}

func stopEngine() {
	if historySession != nil {
		if owner := currentOwner.Load(); owner != nil && owner.history != nil {
			owner.history.close()
		}
		closeSession(historySession)
		historySession = nil
	}
	if c := engine.Swap(nil); c != nil {
		if runtimeState.mounted() {
			unmountTunnel(c)
		}
		c.call("engine.stop", object{})
		closeSession(c.session)
	}
	C.concord_set_platform_host(nil)
	currentOwner.Store(nil)
}
