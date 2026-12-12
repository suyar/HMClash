//go:build ohos && cgo

package main

/*
#include "dart_native_api.h"
typedef bool (*Post)(Dart_Port, Dart_CObject*);
static inline bool sendBytes(Post post, Dart_Port port, uint8_t *data, intptr_t length) {
    Dart_CObject object = {.type = Dart_CObject_kTypedData};
    object.value.as_typed_data.type = Dart_TypedData_kUint8;
    object.value.as_typed_data.values = data;
    object.value.as_typed_data.length = length;
    return post(port, &object);
}
*/
import "C"

import (
	"core"
	"net"
	"os"
	"strconv"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

func postBytes(post C.Post, port C.Dart_Port, data []byte) bool {
	return bool(C.sendBytes(post, port, (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data))), C.intptr_t(len(data))))
}

func sender(post C.Post, port C.Dart_Port) func([]byte) {
	return func(data []byte) { postBytes(post, port, data) }
}

//export HMInvoke
func HMInvoke(post C.Post, port C.Dart_Port, request *C.char) {
	core.InvokeMethod(C.GoString(request), sender(post, port))
}

//export HMDns
func HMDns(servers *C.char) {
	core.UpdateDns(C.GoString(servers))
}

//export HMEvents
func HMEvents(post C.Post, port C.Dart_Port) {
	if port == 0 {
		core.SetEventListener(nil)
		return
	}
	core.SetEventListener(sender(post, port))
}

// Abstract sockets have no filesystem ACL. Check the kernel-reported UID at both ends.
func ipcName(probe bool) string {
	name := "@hmclash-vpn-" + strconv.Itoa(os.Getuid())
	if probe {
		return name + "-probe"
	}
	return name
}

func sameApp(c *net.UnixConn) bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	var peer *syscall.Ucred
	err = raw.Control(func(fd uintptr) {
		peer, _ = syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
	})
	return err == nil && peer != nil && peer.Uid == uint32(os.Getuid())
}

type vpnStream struct {
	writes chan []byte
	done   chan struct{}
}

var streams sync.Map

//export HMConnect
func HMConnect(post C.Post, port C.Dart_Port, probe C.int) {
	stream := &vpnStream{writes: make(chan []byte, 64), done: make(chan struct{})}
	streams.Store(port, stream)
	go func() {
		defer postBytes(post, port, []byte{})
		defer HMDisconnect(port)
		conn, err := net.DialTimeout("unix", ipcName(probe != 0), time.Second)
		if err != nil {
			return
		}
		defer conn.Close()
		if !sameApp(conn.(*net.UnixConn)) {
			return
		}
		go func() {
			defer conn.Close()
			for {
				select {
				case data := <-stream.writes:
					_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
					if _, err := conn.Write(data); err != nil {
						return
					}
				case <-stream.done:
					return
				}
			}
		}()
		buf := make([]byte, 65536)
		for {
			n, err := conn.Read(buf)
			if n > 0 && !postBytes(post, port, buf[:n]) {
				return
			}
			if err != nil {
				return
			}
		}
	}()
}

//export HMWrite
func HMWrite(port C.Dart_Port, data *C.char) C.int {
	if v, ok := streams.Load(port); ok {
		select {
		case v.(*vpnStream).writes <- []byte(C.GoString(data)):
			return 1
		default:
		}
	}
	return 0
}

//export HMDisconnect
func HMDisconnect(port C.Dart_Port) {
	if v, ok := streams.LoadAndDelete(port); ok {
		close(v.(*vpnStream).done)
	}
}

func main() {}
