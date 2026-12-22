# vjvm-go — Go bindings for the vjvm Java runtime

Package `vjvm` embeds the [vjvm](../../README.md) Java 17 bytecode interpreter
into Go programs through its C-ABI shared library (`capi/`). Java classes
compiled with `javac` execute inside the embedded runtime — no JVM is
installed or invoked at runtime.

## Prerequisites

1. Build the shared library from the repository root:

   ```
   capi\build.bat      (Windows → bin\vjvm_capi.dll)
   capi/build.sh       (Linux/macOS → bin\libvjvm_capi.so)
   ```

   The library is compiled with `-gc none`: VM objects live for the process
   lifetime, matching JVM semantics and avoiding garbage-collection from
   foreign (Go) threads.

2. The Go package itself is ordinary Go (module `vjvm`, import path
   `vjvm/go/vjvm`). On Windows the loader is pure Go (`LoadLibrary`); on
   other platforms it uses `dlopen` (cgo).

## Usage

```go
package main

import (
	"fmt"

	vjvm "vjvm/go/vjvm"
)

func main() {
	lib, err := vjvm.Load() // or vjvm.Load("bin/vjvm_capi.dll")
	if err != nil {
		panic(err)
	}
	fmt.Println("vjvm", lib.LibVersion())

	vm, err := lib.NewVM([]string{"out/production/classes"})
	if err != nil {
		panic(err)
	}
	defer vm.Close()

	err = vm.InvokeMain("com/example/Main", "arg1")

	out := vm.TakeStdout()
	fmt.Print(out)
}
```

## API

| symbol | purpose |
|---|---|
| `Load(path ...string) (*Lib, error)` | load the shared library (default search paths, then explicit) |
| `lib.NewVM(classpath []string) (*VM, error)` | create a VM over classpath dirs/JARs |
| `vm.Close() error` | free the VM |
| `vm.InvokeMain(class string, args ...string) error` | run `public static void main(String[])`, join non-daemon threads |
| `vm.TakeStdout() string` | drain captured `System.out` |
| `vm.CallStatic(class, method, desc string, args ...Value) (Value, error)` | invoke a static method by JNI-style descriptor |
| `vm.GetStatic(class, field string) (Value, error)` | read a static field |
| `vm.MakeString(s string) (uint64, error)` | V string → Java `String` reference |
| `vm.StringOf(ref uint64) (string, error)` | Java `String` reference → Go string |
| `StrVal / IntVal / LongVal / DoubleVal / BoolVal / RefVal` | build `Value` arguments |
| `v.AsInt() / AsLong() / AsBool() / AsDouble()` | typed extraction with ok-flags |
| `lib.LibVersion() string` | runtime version string |

### Error model

- `ExitError` — the Java program called `System.exit(n)`; carries `Code int`.
- `JavaError` — an uncaught Java exception escaped `main`; carries the
  rendered `Class`/`Message`.
- `VjvmError` — any other runtime failure (linkage, verification, IO).

## Testing

```
cd go/vjvm
go test .
```

The suite is self-sufficient: when `bin/vjvm_capi.dll` is missing it is
rebuilt with `v` (which must be on `PATH`), and the fixture classes
(`Hello`, `Exc`, `Capi` from `test/java/`) are compiled with `javac` when
absent — matching the main repository's golden-suite workflow.
