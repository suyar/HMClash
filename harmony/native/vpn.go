//go:build ohos && cgo

package main

/*
#cgo LDFLAGS: -lnet_connection -lhilog_ndk.z
#include <network/netmanager/net_connection.h>
#include <hilog/log.h>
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
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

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
type protectedProcess struct{ netID int }

func (p protectedProcess) Protect(fd int) bool {
	return p.netID > 0 && C.bindPhysical(C.int(fd), C.int(p.netID)) == 0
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

func (protectedProcess) ResolveUid(int, string, string) int { return -1 }
func (protectedProcess) ResolvePackage(int) string          { return "" }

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

func serve(ln *net.UnixListener, c *net.UnixConn) {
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
	send(c, &mu, "ready", []byte("true"))
	scanner := bufio.NewScanner(c)
	scanner.Buffer(make([]byte, 65536), 64<<20)
	for scanner.Scan() {
		line := scanner.Text()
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

func runTunnel(fd int, params string) {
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
	core.UpdateDns(opts.Resolvers)
	result := make(chan string, 1)
	core.QuickSetup(string(init), string(opts.Setup), func(message string) { result <- message })
	if <-result != "" || phase.Load() != 1 {
		return
	}
	if opts.TrafficTest {
		go traceProbe()
	}
	started := core.StartTun(protectedProcess{opts.PhysicalNet}, fd, opts.Stack, opts.Address, opts.DNS, string(opts.Options))
	fd = -1
	if !started {
		return
	}
	startIPC(filepath.Join(opts.Home, "harmony-vpn.sock"))
}

func startIPC(path string) {
	if file, err := os.Lstat(path); err == nil && file.Mode()&os.ModeSocket != 0 {
		_ = os.Remove(path)
	}
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return
	}
	if os.Chmod(path, 0600) != nil || !phase.CompareAndSwap(1, 2) {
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
			serve(ln, c)
		}
	}()
}

//export HMProbe
func HMProbe(dir *C.char) C.int {
	tunnelLock.Lock()
	defer tunnelLock.Unlock()
	if !phase.CompareAndSwap(0, 1) {
		return 0
	}
	startIPC(filepath.Join(C.GoString(dir), "hm-probe.sock"))
	if phase.Load() != 2 {
		phase.Store(0)
		return 0
	}
	return 1
}

//export HMStart
func HMStart(fd C.int, value *C.char) C.int {
	if !phase.CompareAndSwap(0, 1) {
		_ = syscall.Close(int(fd))
		return 0
	}
	go runTunnel(int(fd), C.GoString(value))
	return 1
}

//export HMState
func HMState() C.int { return C.int(phase.Load()) }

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
