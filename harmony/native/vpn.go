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
*/
import "C"
import (
	"bufio"
	"bytes"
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
)

type tunnelOptions struct {
	Home        string
	Version     int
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
	history     *usageStore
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
	updateNetwork(C.GoString(addresses), old != int32(id))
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

func serve(ln *net.UnixListener, c *net.UnixConn, owner *protectedProcess) {
	defer c.Close()
	var mu sync.Mutex
	tunnelLock.Lock()
	if local != ln {
		tunnelLock.Unlock()
		return
	}
	client = c
	tunnelLock.Unlock()
	defer func() {
		tunnelLock.Lock()
		if client == c {
			client = nil
		}
		tunnelLock.Unlock()
	}()
	if owner != nil {
		owner.reloadCatalog()
	}
	session := openSession(func(data []byte) { send(c, &mu, "event", data) })
	if session == nil {
		return
	}
	defer closeSession(session)
	send(c, &mu, "ready", runtimeState.snapshot(true))
	scanner := bufio.NewScanner(c)
	scanner.Buffer(make([]byte, 65536), 64<<20)
	for scanner.Scan() {
		line := scanner.Text()
		key, arg, _ := strings.Cut(line, " ")
		op, _, _ := strings.Cut(key, ":")
		if op == "history" {
			ok := owner != nil && owner.history != nil && owner.history.command(arg)
			send(c, &mu, key, []byte(strconv.FormatBool(ok)))
			continue
		}
		if op == "snapshot" {
			send(c, &mu, key, runtimeState.snapshot(true))
			continue
		}
		if op == "mount" || op == "unmount" {
			result := changeTunnel(owner, op, arg)
			send(c, &mu, key, runtimeState.snapshot(result))
			continue
		}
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
		if strings.HasPrefix(line, "ping ") {
			id := strings.TrimPrefix(line, "ping ")
			if _, err := strconv.ParseUint(id, 10, 64); err != nil {
				return
			}
			send(c, &mu, id, []byte(`{"id":"`+id+`","result":true}`))
			continue
		}
		if !sendFrame(session, []byte(line)) {
			return
		}
	}
}

var runtimeState tunnelRuntime
var tunOperation atomic.Int32

func changeTunnel(owner *protectedProcess, command, params string) bool {
	line := command
	if command == "mount" {
		if params == "" {
			return false
		}
		line += " " + params
	} else if params != "" {
		return false
	}
	if owner == nil || owner.resolver == 0 || len(line) > 512*1024 || phase.Load() != 2 {
		return false
	}
	id := ownerSequence.Add(1)
	op := runtimeState.begin(id, params)
	if op == nil {
		return false
	}
	msg := C.CString("change " + strconv.FormatUint(uint64(id), 10) + " " + line)
	queued := C.requestOwner(owner.resolver, 0, msg)
	C.free(unsafe.Pointer(msg))
	if queued == 0 {
		runtimeState.finish(id, false, runtimeState.mounted(), "dispatch")
		return false
	}
	select {
	case ok := <-op.done:
		return ok
	case <-time.After(40 * time.Second):
		return runtimeState.expire(op)
	}
}

//export HMComplete
func HMComplete(id C.uint32_t, ok C.int, mounted C.int, reason *C.char) C.int {
	if runtimeState.finish(uint32(id), ok != 0, mounted != 0, C.GoString(reason)) {
		return 1
	}
	return 0
}

//export HMTunState
func HMTunState() C.int { return C.int(tunOperation.Load()) }

//export HMTunnel
func HMTunnel(fd C.int, value *C.char) C.int {
	if phase.Load() != 2 || tunOperation.Swap(1) == 1 {
		if fd >= 0 {
			_ = syscall.Close(int(fd))
		}
		return 0
	}
	params := C.GoString(value)
	go func() {
		tunnelLock.Lock()
		defer tunnelLock.Unlock()
		raw := int(fd)
		ok := false
		c := engine.Load()
		if phase.Load() == 2 && c != nil {
			if raw < 0 {
				ok = unmountTunnel(c)
			} else {
				var opts tunnelOptions
				ok = json.Unmarshal([]byte(params), &opts) == nil && mountTunnel(c, &raw, opts)
				if !ok {
					unmountTunnel(c)
				}
			}
		}
		if raw >= 0 {
			_ = syscall.Close(raw)
		}
		if ok {
			tunOperation.Store(2)
		} else {
			tunOperation.Store(-1)
		}
	}()
	return 1
}

var leaseMu sync.Mutex
var leaseFD = -1

//export HMCoreLease
func HMCoreLease(acquire C.int) C.int {
	leaseMu.Lock()
	defer leaseMu.Unlock()
	if acquire == 0 {
		if leaseFD >= 0 {
			_ = syscall.Close(leaseFD)
			leaseFD = -1
		}
		return 1
	}
	if leaseFD >= 0 {
		return 1
	}
	fd, err := syscall.Socket(syscall.AF_UNIX, syscall.SOCK_STREAM|syscall.SOCK_CLOEXEC, 0)
	if err != nil {
		return 0
	}
	if syscall.Bind(fd, &syscall.SockaddrUnix{Name: ipcName(false) + "-owner"}) != nil {
		_ = syscall.Close(fd)
		return 0
	}
	leaseFD = fd
	return 1
}

func runHost(params string, resolver C.uintptr_t) {
	tunnelLock.Lock()
	defer tunnelLock.Unlock()
	defer func() {
		if phase.Load() != 2 {
			stopEngine()
			HMCoreLease(0)
			phase.Store(-1)
		}
	}()
	var opts tunnelOptions
	if json.Unmarshal([]byte(params), &opts) != nil || !filepath.IsAbs(opts.Home) {
		return
	}
	if HMCoreLease(1) == 0 || os.Setenv("HM_VPN_CORE", "1") != nil {
		return
	}
	physicalNet.Store(int32(opts.PhysicalNet))
	owner := &protectedProcess{resolver: resolver, canIdentify: opts.Version >= 23, names: make(map[int]string), home: opts.Home}
	owner.reloadCatalog()
	if !startEngine(owner, opts) || phase.Load() != 1 {
		return
	}
	owner.history = startHistory(opts.Home)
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
	runtimeState.reset(started)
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
			serve(ln, c, owner)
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
	if !startConcord() {
		phase.Store(0)
		return 0
	}
	startIPC(true, nil)
	if phase.Load() != 2 {
		phase.Store(0)
		return 0
	}
	return 1
}

//export HMHost
func HMHost(value *C.char, resolver C.uintptr_t) C.int {
	if resolver == 0 || !phase.CompareAndSwap(0, 1) {
		return 0
	}
	tunOperation.Store(0)
	go runHost(C.GoString(value), resolver)
	return 1
}

//export HMState
func HMState() C.int { return C.int(phase.Load()) }

//export HMTraffic
func HMTraffic(onlyProxy C.int) *C.char {
	return C.CString(currentTraffic(onlyProxy != 0))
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

	if os.Getenv("HM_VPN_CORE") == "1" {
		stopEngine()
		HMCoreLease(0)
	}
	phase.Store(0)
}
