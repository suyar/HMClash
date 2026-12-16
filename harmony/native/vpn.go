//go:build ohos && cgo

package main

/*
#cgo LDFLAGS: -lnet_connection -lhilog_ndk.z
#include <network/netmanager/net_connection.h>
#include <hilog/log.h>
#include <stdint.h>
#include <stdlib.h>
static int requestOwner(uintptr_t resolver, uint32_t id, const char *value) {
    return ((int (*)(uint32_t, const char *))resolver)(id, value);
}
static int bindPhysical(int fd, int id) {
    NetConn_NetHandle handle = { .netId = id };
    int code = OH_NetConn_BindSocket(fd, &handle);
    if (code) OH_LOG_Print(LOG_APP, LOG_WARN, 0, "HMClash", "Socket bind failed %{public}d", code);
    return code;
}
static void probeStatus(int rejected) {
    OH_LOG_Print(LOG_APP, LOG_INFO, 0, "HMClash", "Probe route %{public}s", rejected ? "REJECT" : "DIRECT");
}
*/
import "C"
import (
	"bufio"
	"bytes"
	"core"
	"encoding/json"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"

	"github.com/metacubex/mihomo/log"
)

type tunnelOptions struct {
	Home        string
	Setup       json.RawMessage
	Version     int
	Stack       string
	Address     string
	DNS         string
	Resolvers   string
	Options     json.RawMessage
	PhysicalNet int
	TrafficTest bool
}

// The ArkTS extension requires a successful protectProcessNet before handing us the descriptor.
type protectedProcess struct {
	resolver    C.uintptr_t
	canIdentify bool
	mu          sync.Mutex
	names       map[int]string
	home        string
	catalog     appCatalog
}

var physicalNet atomic.Int32

func (p *protectedProcess) Protect(fd int) bool {
	id := physicalNet.Load()
	return id > 0 && C.bindPhysical(C.int(fd), C.int(id)) == 0
}

//export HMNetwork
func HMNetwork(id C.int, addresses *C.char) {
	if phase.Load() != 2 || id < 0 {
		return
	}
	old := physicalNet.Swap(int32(id))
	core.UpdateDns(physicalResolvers(C.GoString(addresses)))
	if old != int32(id) {
		core.ResetNetwork()
	}
}

func traceProbe() {
	sub := log.Subscribe()
	defer log.UnSubscribe(sub)
	timeout := time.After(12 * time.Second)
	for {
		select {
		case event, ok := <-sub:
			if !ok {
				return
			}
			if event.LogLevel != log.INFO || !strings.Contains(event.Payload, "developer.huawei.com:443") {
				continue
			}
			switch {
			case strings.Contains(event.Payload, "REJECT"):
				C.probeStatus(1)
			case strings.Contains(event.Payload, "DIRECT"):
				C.probeStatus(0)
			}
		case <-timeout:
			return
		}
	}
}

var ownerSequence atomic.Uint32
var ownerReplies sync.Map
var ownerSlots = make(chan struct{}, 128)

//export HMOwnerReply
func HMOwnerReply(id C.uint32_t, result *C.char) {
	if pending, ok := ownerReplies.LoadAndDelete(uint32(id)); ok {
		pending.(chan string) <- C.GoString(result)
	}
}

func (p *protectedProcess) ResolveUid(protocol int, source, target string) int {
	if !p.canIdentify || p.resolver == 0 || (protocol != syscall.IPPROTO_TCP && protocol != syscall.IPPROTO_UDP) {
		return -1
	}
	src, err := netip.ParseAddrPort(source)
	if err != nil || src.Port() == 0 {
		return -1
	}
	dst, err := netip.ParseAddrPort(target)
	if err != nil || dst.Port() == 0 {
		return -1
	}
	select {
	case ownerSlots <- struct{}{}:
		defer func() { <-ownerSlots }()
	default:
		return -1
	}
	id := ownerSequence.Add(1)
	answer := make(chan string, 1)
	ownerReplies.Store(id, answer)
	defer ownerReplies.Delete(id)
	value := C.CString(strings.Join([]string{
		strconv.Itoa(protocol),
		src.Addr().Unmap().String(), strconv.Itoa(int(src.Port())),
		dst.Addr().Unmap().String(), strconv.Itoa(int(dst.Port())),
	}, "|"))
	queued := C.requestOwner(p.resolver, C.uint32_t(id), value)
	C.free(unsafe.Pointer(value))
	if queued == 0 {
		return -1
	}
	select {
	case response := <-answer:
		raw, name, ok := strings.Cut(response, "|")
		uid, err := strconv.Atoi(raw)
		if !ok || err != nil || uid < 0 {
			return -1
		}
		p.mu.Lock()
		p.names[uid] = name
		p.mu.Unlock()
		return uid
	case <-time.After(150 * time.Millisecond):
		return -1
	}
}

func (p *protectedProcess) ResolvePackage(uid int) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.catalog.resolve(uid, p.names[uid])
}

func (p *protectedProcess) reloadCatalog() bool {
	catalog, ok := readCatalog(p.home)
	p.mu.Lock()
	p.catalog = catalog
	p.mu.Unlock()
	return ok
}

type applicationList struct {
	Names  []string
	Hidden int
}

func (p *protectedProcess) applications() applicationList {
	apps := applicationList{Names: []string{}}
	if p != nil {
		p.mu.Lock()
		for uid, systemName := range p.names {
			name := p.catalog.resolve(uid, systemName)
			if name == "" {
				apps.Hidden++
			} else {
				apps.Names = append(apps.Names, name)
			}
		}
		p.mu.Unlock()
	}
	sort.Strings(apps.Names)
	return apps
}

var (
	phase      atomic.Int32
	tunnelLock sync.Mutex
	local      *net.UnixListener
	client     *net.UnixConn
)

func send(c *net.UnixConn, mu *sync.Mutex, id string, data []byte) {
	var frame bytes.Buffer
	frame.WriteString(id)
	frame.WriteByte(' ')
	if json.Compact(&frame, data) != nil {
		_ = c.Close()
		return
	}
	frame.WriteByte('\n')
	mu.Lock()
	defer mu.Unlock()
	_ = c.SetWriteDeadline(time.Now().Add(10 * time.Second))
	if _, err := c.Write(frame.Bytes()); err != nil {
		_ = c.Close()
	}
}

func serve(ln *net.UnixListener, c *net.UnixConn, owner *protectedProcess, started int64) {
	defer c.Close()
	var mu sync.Mutex
	tunnelLock.Lock()
	if local != ln {
		tunnelLock.Unlock()
		return
	}
	client = c
	core.SetEventListener(func(data []byte) { send(c, &mu, "event", data) })
	tunnelLock.Unlock()
	defer func() {
		tunnelLock.Lock()
		if client == c {
			client = nil
			core.SetEventListener(nil)
		}
		tunnelLock.Unlock()
	}()
	if owner != nil {
		owner.reloadCatalog()
	}
	send(c, &mu, "ready", []byte(strconv.FormatInt(started, 10)))
	scanner := bufio.NewScanner(c)
	scanner.Buffer(make([]byte, 65536), 64<<20)
	for scanner.Scan() {
		line := scanner.Text()
		if line == "catalog" {
			ok := owner != nil && owner.reloadCatalog()
			send(c, &mu, "catalog", []byte(strconv.FormatBool(ok)))
			continue
		}
		status := strings.HasPrefix(line, "status ") && len(line) <= 2048
		if line == "release" || status {
			if owner != nil && owner.resolver != 0 {
				msg := C.CString(line)
				queued := C.requestOwner(owner.resolver, 0, msg)
				C.free(unsafe.Pointer(msg))
				if queued != 0 {
					continue
				}
			}
			if !status {
				send(c, &mu, "release", []byte("false"))
			}
			continue
		}
		if line == "apps" {
			list, _ := json.Marshal(owner.applications())
			send(c, &mu, "apps", list)
			continue
		}
		var call struct{ ID string }
		if json.Unmarshal([]byte(line), &call) != nil {
			return
		}
		if _, err := strconv.ParseUint(call.ID, 10, 64); err != nil {
			return
		}
		core.InvokeMethod(line, func(data []byte) { send(c, &mu, call.ID, data) })
	}
}

func runTunnel(fd int, params string, resolver C.uintptr_t) {
	tunnelLock.Lock()
	defer tunnelLock.Unlock()
	defer func() {
		if fd >= 0 {
			_ = syscall.Close(fd)
		}
		if phase.Load() != 2 {
			core.StopTun()
			core.StopListener()
			phase.Store(-1)
		}
	}()
	var opts tunnelOptions
	if json.Unmarshal([]byte(params), &opts) != nil || !filepath.IsAbs(opts.Home) || opts.PhysicalNet <= 0 {
		return
	}
	if os.Setenv("HM_VPN_CORE", "1") != nil {
		return
	}
	init, _ := json.Marshal(core.InitParams{HomeDir: opts.Home, Version: opts.Version})
	core.UpdateDns(physicalResolvers(opts.Resolvers))
	result := make(chan string, 1)
	core.QuickSetup(string(init), string(opts.Setup), func(message string) { result <- message })
	if <-result != "" || phase.Load() != 1 {
		return
	}
	if opts.TrafficTest {
		go traceProbe()
	}
	physicalNet.Store(int32(opts.PhysicalNet))
	owner := &protectedProcess{resolver: resolver, canIdentify: opts.Version >= 23, names: make(map[int]string), home: opts.Home}
	owner.reloadCatalog()
	started := core.StartTun(owner, fd, opts.Stack, opts.Address, opts.DNS, string(opts.Options))
	fd = -1
	if !started {
		return
	}
	startIPC(false, owner)
}

func startIPC(probe bool, owner *protectedProcess) {
	started := time.Now().UnixMilli()
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: ipcName(probe), Net: "unix"})
	if err != nil {
		return
	}
	if !phase.CompareAndSwap(1, 2) {
		_ = ln.Close()
		return
	}
	local = ln
	go func() {
		for {
			c, err := ln.AcceptUnix()
			if err != nil {
				return
			}
			if !sameApp(c) {
				_ = c.Close()
				continue
			}
			serve(ln, c, owner, started)
		}
	}()
}

//export HMProbe
func HMProbe() C.int {
	tunnelLock.Lock()
	defer tunnelLock.Unlock()
	if !phase.CompareAndSwap(0, 1) {
		return 0
	}
	startIPC(true, nil)
	if phase.Load() != 2 {
		phase.Store(0)
		return 0
	}
	return 1
}

//export HMStart
func HMStart(fd C.int, value *C.char, resolver C.uintptr_t) C.int {
	if !phase.CompareAndSwap(0, 1) {
		_ = syscall.Close(int(fd))
		return 0
	}
	go runTunnel(int(fd), C.GoString(value), resolver)
	return 1
}

//export HMState
func HMState() C.int { return C.int(phase.Load()) }

//export HMTraffic
func HMTraffic(onlyProxy C.int) *C.char {
	return C.CString(core.GetTraffic(onlyProxy != 0))
}

//export HMStop
func HMStop() {
	phase.Store(-2)
	if os.Getenv("HM_VPN_CORE") == "1" {
		go closeTunnel()
	} else {
		closeTunnel()
	}
}

func closeTunnel() {
	tunnelLock.Lock()
	defer tunnelLock.Unlock()
	if local != nil {
		_ = local.Close()
		local = nil
	}
	if client != nil {
		_ = client.Close()
		client = nil
	}
	core.SetEventListener(nil)
	if os.Getenv("HM_VPN_CORE") == "1" {
		core.StopTun()
		core.StopListener()
	}
	phase.Store(0)
}
