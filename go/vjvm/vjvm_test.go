package vjvm

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// repoRoot resolves the vjvm repository root from this package directory.
func repoRoot(t *testing.T) string {
	t.Helper()
	abs, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	return abs
}

// ensureFixture compiles a java fixture when its class file is missing.
func ensureFixture(t *testing.T, root, name string) {
	t.Helper()
	classFile := filepath.Join(root, "test", "classes", name+".class")
	if _, err := os.Stat(classFile); err == nil {
		return
	}
	src := filepath.Join(root, "test", "java", name+".java")
	cmd := exec.Command("javac", "-d", filepath.Join(root, "test", "classes"), src)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Skipf("javac failed for %s: %v (%s)", name, err, out)
	}
}

// newTestVM builds the DLL when missing, compiles fixtures, and returns a VM.
func newTestVM(t *testing.T) *VM {
	t.Helper()
	root := repoRoot(t)

	dll := filepath.Join(root, "bin", "vjvm_capi.dll")
	if _, err := os.Stat(dll); err != nil {
		build := exec.Command("v", "-enable-globals", "-gc", "none", "-shared", "-prod", "-o", dll, "capi/capi.v")
		build.Dir = root
		if out, err := build.CombinedOutput(); err != nil {
			t.Skipf("cannot build vjvm_capi.dll (need v on PATH): %v\n%s", err, out)
		}
	}
	for _, fx := range []string{"Hello", "Exc", "Capi"} {
		ensureFixture(t, root, fx)
	}

	l, err := Load(dll)
	if err != nil {
		t.Fatal(err)
	}
	vm, err := l.NewVM([]string{filepath.Join(root, "test", "classes")})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = vm.Close() })
	return vm
}

func TestVersion(t *testing.T) {
	root := repoRoot(t)
	dll := filepath.Join(root, "bin", "vjvm_capi.dll")
	if _, err := os.Stat(dll); err != nil {
		t.Skip("dll not built and v unavailable")
	}
	l, err := Load(dll)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(l.Version, "vjvm-capi") {
		t.Fatalf("unexpected version %q", l.Version)
	}
}

func TestInvokeMainStdout(t *testing.T) {
	vm := newTestVM(t)
	if err := vm.InvokeMain("Hello"); err != nil {
		t.Fatal(err)
	}
	out := vm.TakeStdout()
	if !strings.Contains(out, "Hello from vjvm!") {
		t.Fatalf("stdout missing greeting: %q", out)
	}
	if vm.TakeStdout() != "" {
		t.Fatal("TakeStdout did not drain")
	}
}

func TestInvokeMainExitCode(t *testing.T) {
	vm := newTestVM(t)
	err := vm.InvokeMain("Capi", "exit:7") // Capi.main routes exit codes
	var ee *ExitError
	if !errorsAs(err, &ee) {
		t.Fatalf("expected ExitError, got %v", err)
	}
	if ee.Code != 7 {
		t.Fatalf("exit code = %d, want 7", ee.Code)
	}
}

func TestInvokeMainUncaught(t *testing.T) {
	vm := newTestVM(t)
	err := vm.InvokeMain("Exc")
	var je *JavaError
	if !errorsAs(err, &je) {
		t.Fatalf("expected JavaError, got %v", err)
	}
	if je.Message == "" {
		t.Fatal("empty exception message")
	}
}

func TestCallStaticAdd(t *testing.T) {
	vm := newTestVM(t)
	r, err := vm.CallStatic("Capi", "add", "(II)I", IntVal(20), IntVal(22))
	if err != nil {
		t.Fatal(err)
	}
	if v, ok := r.AsInt(); !ok || v != 42 {
		t.Fatalf("add = %v, want 42", r)
	}
}

func TestCallStaticGreet(t *testing.T) {
	vm := newTestVM(t)
	r, err := vm.CallStatic("Capi", "greet", "(Ljava/lang/String;)Ljava/lang/String;", StrVal("go"))
	if err != nil {
		t.Fatal(err)
	}
	s, err := vm.StringOf(r.Ref)
	if err != nil {
		t.Fatal(err)
	}
	if s != "hi go" {
		t.Fatalf("greet = %q, want %q", s, "hi go")
	}
}

func TestCallStaticHalf(t *testing.T) {
	vm := newTestVM(t)
	r, err := vm.CallStatic("Capi", "half", "(D)D", DoubleVal(9))
	if err != nil {
		t.Fatal(err)
	}
	if v, ok := r.AsDouble(); !ok || v != 4.5 {
		t.Fatalf("half = %v, want 4.5", r)
	}
}

func TestCallStaticUncaught(t *testing.T) {
	vm := newTestVM(t)
	_, err := vm.CallStatic("Capi", "boom", "()V")
	var je *JavaError
	if !errorsAs(err, &je) {
		t.Fatalf("expected JavaError, got %v", err)
	}
	if !strings.Contains(je.Message, "capi boom") {
		t.Fatalf("message missing cause: %q", je.Message)
	}
}

func TestStringRoundTrip(t *testing.T) {
	vm := newTestVM(t)
	ref, err := vm.MakeString("héllo wörld ✓")
	if err != nil {
		t.Fatal(err)
	}
	s, err := vm.StringOf(ref)
	if err != nil {
		t.Fatal(err)
	}
	if s != "héllo wörld ✓" {
		t.Fatalf("round trip mismatch: %q", s)
	}
}

// errorsAs is a tiny errors.As stand-in (single level, no wrapping in v1).
func errorsAs(err error, target any) bool {
	if err == nil {
		return false
	}
	switch t := target.(type) {
	case **ExitError:
		if e, ok := err.(*ExitError); ok {
			*t = e
			return true
		}
	case **JavaError:
		if e, ok := err.(*JavaError); ok {
			*t = e
			return true
		}
	}
	return false
}
