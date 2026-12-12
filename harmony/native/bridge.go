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
	"unsafe"
)

func sender(post C.Post, port C.Dart_Port) func([]byte) {
	return func(data []byte) {
		C.sendBytes(post, port, (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data))), C.intptr_t(len(data)))
	}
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

func main() {}
