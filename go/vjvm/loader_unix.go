//go:build !windows

package vjvm

/*
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>

// vjvm_cval mirrors the V struct CapValue field-for-field.
typedef struct {
	int32_t tag;
	int64_t i;
	double f;
	uint64_t ref;
} vjvm_cval;

// per-signature trampolines for dlsym'd vjvm C-ABI functions

static char* tr_version(char* (*fn)(void)) { return fn(); }
static uint64_t tr_new_vm(uint64_t (*fn)(int32_t, char*), int32_t a, char* b) { return fn(a, b); }
static void tr_free_vm(void (*fn)(uint64_t), uint64_t a) { fn(a); }
static int32_t tr_invoke_main(int32_t (*fn)(uint64_t, char*, char*), uint64_t a, char* b, char* c) { return fn(a, b, c); }
static char* tr_str_of_handle(char* (*fn)(uint64_t), uint64_t a) { return fn(a); }
static int32_t tr_exit_code(int32_t (*fn)(uint64_t), uint64_t a) { return fn(a); }
static uint64_t tr_make_string(uint64_t (*fn)(uint64_t, char*), uint64_t a, char* b) { return fn(a, b); }
static char* tr_string_of(char* (*fn)(uint64_t, uint64_t), uint64_t a, uint64_t b) { return fn(a, b); }
static int32_t tr_call_static(int32_t (*fn)(uint64_t, char*, char*, char*, vjvm_cval*, int32_t, vjvm_cval*),
	uint64_t a, char* b, char* c, char* d, vjvm_cval* e, int32_t g, vjvm_cval* h) { return fn(a, b, c, d, e, g, h); }
static int32_t tr_get_static(int32_t (*fn)(uint64_t, char*, char*, vjvm_cval*),
	uint64_t a, char* b, char* c, vjvm_cval* d) { return fn(a, b, c, d); }
*/
import "C"

import (
	"errors"
	"fmt"
	"unsafe"
)

// lib is a loaded vjvm C-ABI shared library (Unix: dlopen).
type lib struct {
	handle unsafe.Pointer
}

func openLib(path string) (*lib, error) {
	cpath := C.CString(path)
	defer C.free(unsafe.Pointer(cpath))
	h := C.dlopen(cpath, C.RTLD_NOW|C.RTLD_LOCAL)
	if h == nil {
		return nil, fmt.Errorf("vjvm: cannot load %s (dlopen failed)", path)
	}
	return &lib{handle: h}, nil
}

func (l *lib) mustSym(name string) unsafe.Pointer {
	s := l.sym(name)
	if s == nil {
		panic("vjvm: missing symbol " + name)
	}
	return s
}

func (l *lib) sym(name string) unsafe.Pointer {
	cname := C.CString(name)
	defer C.free(unsafe.Pointer(cname))
	return C.dlsym(l.handle, cname)
}

func libVersion(l *lib) string {
	return ptrToString(trVersion(l.mustSym("vjvm_version")))
}

func libNewVM(l *lib, cp []string) (uint64, error) {
	blob := nulBlob(cp)
	bp := cBytes(blob)
	r := trNewVM(l.mustSym("vjvm_new_vm"), int32(len(cp)), bp)
	if r == 0 {
		return 0, errors.New("vjvm: new_vm failed")
	}
	return r, nil
}

func libFreeVM(l *lib, h uint64) {
	trFreeVM(l.mustSym("vjvm_free_vm"), h)
}

func libInvokeMain(l *lib, h uint64, class string, args []string) (int32, error) {
	cp := cBytes(class)
	argv := nulBlob(args)
	return trInvokeMain(l.mustSym("vjvm_invoke_main"), h, cp, argv), nil
}

func libLastExitCode(l *lib, h uint64) (int32, error) {
	return trExitCode(l.mustSym("vjvm_last_exit_code"), h), nil
}

func libTakeStdout(l *lib, h uint64) (string, error) {
	return ptrToString(trStrOfHandle(l.mustSym("vjvm_take_stdout"), h)), nil
}

func libLastError(l *lib, h uint64) string {
	return ptrToString(trStrOfHandle(l.mustSym("vjvm_last_error"), h))
}

func libMakeString(l *lib, h uint64, s string) (uint64, error) {
	sp := cBytes(s)
	return trMakeString(l.mustSym("vjvm_make_string"), h, sp), nil
}

func libStringOf(l *lib, h uint64, ref uint64) (string, error) {
	return ptrToString(trStringOf(l.mustSym("vjvm_string_of"), h, ref)), nil
}

func libCallStatic(l *lib, h uint64, cls, method, desc string, cvals []capValue) (Value, error) {
	cp, mp, dp := cBytes(cls), cBytes(method), cBytes(desc)
	var argp *C.vjvm_cval
	if len(cvals) > 0 {
		argp = (*C.vjvm_cval)(unsafe.Pointer(&cvals[0]))
	}
	var out C.vjvm_cval
	r := trCallStatic(l.mustSym("vjvm_call_static"), h, cp, mp, dp, argp, int32(len(cvals)), &out)
	if r != statusOK {
		return Value{}, statusToError(l, h, r)
	}
	return capToValue(out), nil
}

func libGetStatic(l *lib, h uint64, cls, field string) (Value, error) {
	cp, fp := cBytes(cls), cBytes(field)
	var out C.vjvm_cval
	r := trGetStatic(l.mustSym("vjvm_get_static"), h, cp, fp, &out)
	if r != statusOK {
		return Value{}, statusToError(l, h, r)
	}
	return capToValue(out), nil
}

func nulBlob(parts []string) []byte {
	blob := make([]byte, 0, 64)
	for _, p := range parts {
		blob = append(blob, p...)
		blob = append(blob, 0)
	}
	return blob
}

func cBytes(s string) *byte {
	b := make([]byte, len(s)+1)
	copy(b, s)
	return &b[0]
}

func ptrToString(ptr uintptr) string {
	if ptr == 0 {
		return ""
	}
	var n int
	for {
		b := *(*byte)(unsafe.Pointer(ptr + uintptr(n)))
		if b == 0 {
			break
		}
		n++
	}
	if n == 0 {
		return ""
	}
	return string(unsafe.Slice((*byte)(unsafe.Pointer(ptr)), n))
}

func statusToError(l *lib, h uint64, st int32) error {
	msg := libLastError(l, h)
	switch st {
	case statusExit:
		code, _ := libLastExitCode(l, h)
		return &ExitError{Code: int(code)}
	case statusUncaught:
		return &JavaError{Message: msg}
	case statusMisuse:
		if msg == "" {
			msg = "misuse of the vjvm C-ABI"
		}
		return &VjvmError{Message: msg}
	default:
		if msg == "" {
			msg = "unknown vjvm error"
		}
		return &VjvmError{Message: msg}
	}
}
