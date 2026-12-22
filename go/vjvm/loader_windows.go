//go:build windows

package vjvm

import (
	"errors"
	"syscall"
	"unsafe"
)

// lib is a loaded vjvm C-ABI shared library (Windows: LoadLibrary).
type lib struct {
	dll *syscall.LazyDLL
}

func openLib(path string) (*lib, error) {
	dll := syscall.NewLazyDLL(path)
	if err := dll.Load(); err != nil {
		return nil, err
	}
	return &lib{dll: dll}, nil
}

func (l *lib) call(name string, args ...uintptr) (uintptr, error) {
	proc := l.dll.NewProc(name)
	r1, _, callErr := proc.Call(args...)
	// cdecl on Windows: callErr is errno noise; real failures are reported
	// through the vjvm status codes, so only surface missing-proc errors.
	if callErr != nil && callErr == syscall.Errno(126) { // ERROR_PROC_NOT_FOUND
		return 0, errors.New("vjvm: missing symbol " + name)
	}
	return r1, nil
}

func libVersion(l *lib) string {
	r, _ := l.call("vjvm_version")
	return ptrToString(r)
}

func libNewVM(l *lib, cp []string) (uint64, error) {
	blob := nulBlob(cp)
	r, err := l.call("vjvm_new_vm", uintptr(int32(len(cp))), uintptr(unsafe.Pointer(&blob[0])))
	if err != nil {
		return 0, err
	}
	if r == 0 {
		return 0, errors.New("vjvm: new_vm failed")
	}
	return uint64(r), nil
}

func libFreeVM(l *lib, h uint64) {
	_, _ = l.call("vjvm_free_vm", uintptr(h))
}

func libInvokeMain(l *lib, h uint64, class string, args []string) (int32, error) {
	cp := cBytes(class)
	argv := nulBlob(args)
	var argvp unsafe.Pointer
	if len(argv) > 0 {
		argvp = unsafe.Pointer(&argv[0])
	}
	r, err := l.call("vjvm_invoke_main", uintptr(h), uintptr(unsafe.Pointer(cp)), uintptr(argvp))
	if err != nil {
		return 0, err
	}
	return int32(r), nil
}

func libLastExitCode(l *lib, h uint64) (int32, error) {
	r, err := l.call("vjvm_last_exit_code", uintptr(h))
	if err != nil {
		return 0, err
	}
	return int32(r), nil
}

func libTakeStdout(l *lib, h uint64) (string, error) {
	r, err := l.call("vjvm_take_stdout", uintptr(h))
	if err != nil {
		return "", err
	}
	return ptrToString(r), nil
}

func libLastError(l *lib, h uint64) string {
	r, _ := l.call("vjvm_last_error", uintptr(h))
	return ptrToString(r)
}

func libMakeString(l *lib, h uint64, s string) (uint64, error) {
	r, err := l.call("vjvm_make_string", uintptr(h), uintptr(unsafe.Pointer(cBytes(s))))
	if err != nil {
		return 0, err
	}
	return uint64(r), nil
}

func libStringOf(l *lib, h uint64, ref uint64) (string, error) {
	r, err := l.call("vjvm_string_of", uintptr(h), uintptr(ref))
	if err != nil {
		return "", err
	}
	return ptrToString(r), nil
}

func libCallStatic(l *lib, h uint64, cls, method, desc string, cvals []capValue) (Value, error) {
	cp, mp, dp := cBytes(cls), cBytes(method), cBytes(desc)
	var argp unsafe.Pointer
	if len(cvals) > 0 {
		argp = unsafe.Pointer(&cvals[0])
	}
	var out capValue
	outp := unsafe.Pointer(&out)
	n := len(cvals)
	r, err := l.call("vjvm_call_static", uintptr(h), uintptr(unsafe.Pointer(cp)), uintptr(unsafe.Pointer(mp)), uintptr(unsafe.Pointer(dp)),
		uintptr(argp), uintptr(int32(n)), uintptr(outp))
	if err != nil {
		return Value{}, err
	}
	if r != uintptr(uint32(statusOK)) {
		return Value{}, statusToError(l, h, int32(r))
	}
	return capToValue(out), nil
}

func libGetStatic(l *lib, h uint64, cls, field string) (Value, error) {
	cp, fp := cBytes(cls), cBytes(field)
	var out capValue
	r, err := l.call("vjvm_get_static", uintptr(h), uintptr(unsafe.Pointer(cp)), uintptr(unsafe.Pointer(fp)), uintptr(unsafe.Pointer(&out)))
	if err != nil {
		return Value{}, err
	}
	if r != uintptr(uint32(statusOK)) {
		return Value{}, statusToError(l, h, int32(r))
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

func cBytes(s string) unsafe.Pointer {
	b := make([]byte, len(s)+1)
	copy(b, s)
	return unsafe.Pointer(&b[0])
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
