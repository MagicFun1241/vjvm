// Package vjvm embeds the vjvm Java-in-V interpreter into Go programs.
//
// The package loads the vjvm C-ABI shared library (built with
// `capi/build.bat` or `capi/build.sh` from the vjvm repository) at runtime:
// on Windows via LoadLibrary (pure Go), on other platforms via dlopen (cgo).
//
// Basic usage:
//
//	lib, err := vjvm.Load() // or vjvm.Load("path/to/vjvm_capi.dll")
//	vm, err := lib.NewVM([]string{"out/production/classes"})
//	defer vm.Close()
//	err = vm.InvokeMain("com/example/Main", "arg1")
//	out := vm.TakeStdout()
package vjvm

import (
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
)

// Lib is a loaded vjvm shared library. Create with Load.
type Lib struct {
	impl *lib
	Path string
	// Version is the vjvm-capi version string reported by the library.
	Version string
}

// defaultPaths tried in order when Load is called without an explicit path.
var defaultPaths = []string{
	"bin/vjvm_capi.dll",
	"bin/libvjvm_capi.so",
	"vjvm_capi.dll",
	"libvjvm_capi.so",
}

// Load loads the vjvm C-ABI shared library. With no arguments it searches
// bin/vjvm_capi.dll, bin/libvjvm_capi.so, the bare file names, and the path
// in the VJVM_LIB environment variable.
func Load(path ...string) (*Lib, error) {
	var candidates []string
	if len(path) > 0 && path[0] != "" {
		candidates = append(candidates, path[0])
	} else if env := os.Getenv("VJVM_LIB"); env != "" {
		candidates = append(candidates, env)
	}
	candidates = append(candidates, defaultPaths...)
	var lastErr error
	for _, p := range candidates {
		l, err := openLib(p)
		if err != nil {
			lastErr = err
			continue
		}
		return &Lib{impl: l, Path: p, Version: libVersion(l)}, nil
	}
	if lastErr == nil {
		lastErr = errors.New("vjvm: shared library not found")
	}
	return nil, fmt.Errorf("vjvm: load failed: %w", lastErr)
}

// VM is a running vjvm instance. Create with Lib.NewVM.
type VM struct {
	lib *lib
	h   uint64

	mu sync.Mutex // serializes last_error/stdout single-slot buffers
}

// NewVM creates a vjvm instance with the given classpath entries.
func (l *Lib) NewVM(classpath []string) (*VM, error) {
	h, err := libNewVM(l.impl, classpath)
	if err != nil {
		return nil, err
	}
	return &VM{lib: l.impl, h: h}, nil
}

// Close releases the Go-side handle. The VM's Java state lives for the
// process lifetime (like a real JVM); after Close the VM must not be used.
func (vm *VM) Close() error {
	libFreeVM(vm.lib, vm.h)
	return nil
}

// ExitError reports a System.exit(code) from the invoked Java code.
type ExitError struct {
	Code int
}

func (e *ExitError) Error() string {
	return fmt.Sprintf("java exited with System.exit(%d)", e.Code)
}

// JavaError reports an uncaught Java exception; Message carries the
// exception text (trace captured in the stderr stream).
type JavaError struct {
	Message string
}

func (e *JavaError) Error() string {
	return "uncaught java exception: " + e.Message
}

// VjvmError reports an internal vjvm failure (bad class, missing method, ...).
type VjvmError struct {
	Message string
}

func (e *VjvmError) Error() string { return e.Message }

// InvokeMain runs `public static void main(String[])` on the given class.
// System.exit(code) surfaces as *ExitError; an uncaught Java exception as
// *JavaError (with the trace captured in the stderr sink).
func (vm *VM) InvokeMain(class string, args ...string) error {
	vm.mu.Lock()
	defer vm.mu.Unlock()
	st, err := libInvokeMain(vm.lib, vm.h, class, args)
	if err != nil {
		return err
	}
	switch st {
	case statusOK:
		return nil
	case statusExit:
		code, _ := libLastExitCode(vm.lib, vm.h)
		return &ExitError{Code: int(code)}
	case statusUncaught:
		return &JavaError{Message: libLastError(vm.lib, vm.h)}
	default:
		msg := libLastError(vm.lib, vm.h)
		if msg == "" {
			msg = fmt.Sprintf("invoke_main failed with status %d", st)
		}
		return &VjvmError{Message: msg}
	}
}

// TakeStdout drains everything the Java program printed to System.out since
// the last call (stderr text is mixed into error messages, not here).
func (vm *VM) TakeStdout() string {
	vm.mu.Lock()
	defer vm.mu.Unlock()
	s, err := libTakeStdout(vm.lib, vm.h)
	if err != nil {
		return ""
	}
	return s
}

// MakeString creates a java/lang/String object from a Go string and returns
// its reference handle.
func (vm *VM) MakeString(s string) (uint64, error) {
	vm.mu.Lock()
	defer vm.mu.Unlock()
	return libMakeString(vm.lib, vm.h, s)
}

// StringOf reads a java/lang/String object as a Go string.
func (vm *VM) StringOf(ref uint64) (string, error) {
	vm.mu.Lock()
	defer vm.mu.Unlock()
	return libStringOf(vm.lib, vm.h, ref)
}

// CallStatic invokes `cls.method(desc)` with the given values. StrVal
// arguments are materialized into java/lang/String objects first. Returns
// the (possibly boxed) result.
func (vm *VM) CallStatic(class, method, desc string, args ...Value) (Value, error) {
	vm.mu.Lock()
	defer vm.mu.Unlock()
	cvals := make([]capValue, 0, len(args))
	for _, a := range args {
		if a.Kind == KindRef && a.str != "" {
			ref, err := libMakeString(vm.lib, vm.h, a.str)
			if err != nil {
				return Value{}, err
			}
			cvals = append(cvals, valueToCap(RefVal(ref)))
			continue
		}
		cvals = append(cvals, valueToCap(a))
	}
	return libCallStatic(vm.lib, vm.h, class, method, desc, cvals)
}

// GetStatic reads a static field as a Value.
func (vm *VM) GetStatic(class, field string) (Value, error) {
	vm.mu.Lock()
	defer vm.mu.Unlock()
	return libGetStatic(vm.lib, vm.h, class, field)
}

// StrVal wraps a Go string as a java/lang/String argument for CallStatic.
func StrVal(s string) Value { return Value{Kind: KindRef, str: s} }

// LibVersion returns the library version (see Lib.Version).
func (l *Lib) LibVersion() string { return l.Version }

// defaultLibPathCandidates documents the search order used by Load.
var _ = strings.TrimSpace // keep strings import for future helpers
