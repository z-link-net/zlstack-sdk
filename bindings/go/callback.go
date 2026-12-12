package zlstack

/*
#cgo CFLAGS: -I${SRCDIR}/../../include -I${SRCDIR}/../../../zlstack-abi/include
*/
import "C"

import (
	"sync"
	"unsafe"
)

// daemon 关闭回调的 Go 侧注册表。C 层只安装一个 trampoline（goShutdownTrampoline），
// 由它把事件扇出到这里登记的所有 Go 闭包，避免多次注册互相覆盖（SDK 侧单槽）。
// 注：本文件含 cgo 导出函数，按规则其 C preamble 只能声明、不能定义函数/变量。
var (
	shutdownMu  sync.Mutex
	shutdownCbs []func(interface{})
)

//export goShutdownTrampoline
func goShutdownTrampoline(user_data unsafe.Pointer) {
	_ = user_data // SDK 侧注册时传 NULL，payload 预留
	shutdownMu.Lock()
	cbs := make([]func(interface{}), len(shutdownCbs))
	copy(cbs, shutdownCbs)
	shutdownMu.Unlock()
	for _, cb := range cbs {
		cb(nil)
	}
}
