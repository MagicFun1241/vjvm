# vjvm — a JVM bytecode interpreter in V

`vjvm` is an embeddable Java 17 bytecode interpreter (`class` file major
version 61) written in pure V. It executes javac-compiled classes with no JVM
installed at runtime: full instruction set, exceptions, lambdas and string
concatenation (invokedynamic), records, collections, and Java threads.

```
import vjvm

mut cfg := vjvm.VmConfig{
	class_path: ['out/production/classes']
}
vm := vjvm.new_vm(cfg)!
vm.invoke_main('com/example/Main', ['arg1', 'arg2'])!
```

## Quick start (CLI)

```
v run cmd/vjvm -cp test/classes Hello
v run cmd/vjvm -cp test/lib.jar com/example/Main arg1 arg2
```

`javac` from a JDK 17+ is only needed to *produce* class files; vjvm itself
never touches a JVM.

## What runs

Golden-tested against real Java (`test/java/*.java` compared byte-for-byte
with `java` output):

- arithmetic with Java edge semantics (MIN_VALUE/-1 wraps, shift masking,
  float→int NaN→0 clamping, fcmpl/fcmpg NaN ordering)
- exceptions: throw/catch/finally, chaining, implicit exceptions (NPE,
  ArrayIndexOutOfBounds, ClassCastException, ArithmeticException, ...),
  StackOverflowError as a catchable Java object
- strings as real UTF-16 (`String`, `StringBuilder`, `StringBuffer`), interned
  constants (JVMS 5.1), `String.format` / `printf` formatting
- inheritance, interfaces (incl. default methods), `instanceof`/`checkcast`
  with array covariance
- records (via `java.lang.runtime.ObjectMethods` bootstraps: equals, hashCode,
  toString)
- lambdas and method references (`LambdaMetafactory`: static lambdas, unbound
  receivers, constructor refs, captured instances; `StringConcatFactory`)
- collections: `ArrayList`, `HashMap`, `HashSet`, iterators, `Objects`,
  `Arrays`, `Collections.sort` (with `Comparable` and `Comparator`)
- `java.lang.Thread`: start/join/sleep/interrupt/daemon,
  `synchronized`/monitorenter, `Object.wait/notify/notifyAll` — mapped onto V
  `spawn` + per-object monitors
- JAR classpath entries (hand-rolled ZIP reader, stored + deflate entries)

## Library API (`vm.v`)

```v
pub struct VmConfig {
pub mut:
	class_path       []string            // dirs and .jar files
	parent           ?&ClassLoader       // delegation chain
	verify           bool = true         // structural verification on load
	max_frames       int  = 1024         // Java stack depth -> StackOverflowError
	max_heap_objects u64  = 1_000_000
	max_threads      int  = 256
	sink_stdout      ?fn (&Vm, string)   // capture System.out
	sink_stderr      ?fn (&Vm, string)
	stdin_hook       ?fn () ?string
}

pub fn new_vm(config VmConfig) !&Vm

// execution
vm.invoke_main('com/foo/Main', ['a'])!              // static main(String[]), joins non-daemon threads
vm.invoke('com/foo/Calc', 'add', '(II)I', args)!    // static or instance (receiver as args[0])
vm.call_method(ref, 'toString', [])!                // dynamic dispatch on an object
vm.define_class(name, bytes)!                       // register pre-loaded bytes

// value bridge
s := vm.make_string('hello')!                       // V string -> Java String ref
text := vm.string_of(java_string_value)!            // Java String -> V string
vm.get_static('java/lang/System', 'out')!
vm.class_of(ref)!
```

### Error model

Every failure is a `VmError` (implements V's `IError`): `.format`,
`.verification`, `.linkage`, `.runtime`, `.unsupported`, `.native`, `.io`,
`.exit`. Uncaught Java exceptions surface as `VmError{kind: .uncaught,
exception: ?ObjectRef}` — inspect them via `vm.call_method(exc, 'getMessage',
[])` or print with `vm.print_exception(ref)`.

### Native methods

Provide Java `native` methods from the host:

```v
vm.register_native('com/foo/Glue', 'compute', '(II)I',
	fn (vm &vjvm.Vm, ctx &vjvm.NativeContext, args []vjvm.JavaValue) !vjvm.JavaValue {
		return vjvm.int_value(args[0].i + args[1].i)
	})
```

`NativeContext` carries the thread, receiver and the Java stack snapshot.

## Design notes

- **Values**: `JavaValue` is a tagged union (i64/f64/ObjectRef). long/double
  occupy two frame slots (JVM category 2). Java strings are stored as UTF-16
  `[]u16`; conversion to V strings happens only at the boundary (lone
  surrogates survive inside Java-land).
- **Heap**: `map[u64]&HeapObject` with opaque `ObjectRef{id}` handles. Objects
  use declared slot layouts per class (index-based, race-free across threads).
  Boehm GC reclaims unreachable objects; references never move.
- **Threads**: 1:1 OS threads via V `spawn`. Per-object monitors (recursive,
  with per-waiter channels for wait/notify). Class initialization follows the
  JVMS 5.5 state machine (in-progress blocking, erroneous classes).
- **invokedynamic**: call sites are bootstrapped lazily and cached per BCI.
- **Verification**: structural checks (branch targets, exception tables,
  switch shape) plus a full StackMapTable type-state dataflow pass
  (JVMS §4.10.1: declared-frame continuation, uninitialized-reference
  tracking, handler frames) behind `config.verify`.

## Layout

| file | contents |
|---|---|
| `values.v` | value model, descriptors, errors |
| `classfile.v` | class-file parser (all constant-pool tags, attributes, MUTF-8) |
| `loader.v` / `zip.v` | classpath directories, registered bytes, JAR reader |
| `heap.v` | object table, strings, maps/iterators state |
| `link.v` | resolution, field layouts, class initialization |
| `interp.v` | the full opcode dispatch loop |
| `exec.v` | invocation, exception dispatch, native glue |
| `indy.v` | BootstrapMethods: StringConcatFactory, LambdaMetafactory, ObjectMethods |
| `thread.v` | ThreadState, monitors, Thread lifecycle |
| `verify.v` | structural verification |
| `jdk_*.v` | synthesized JDK classes + natives (core, string, collections) |
| `vm.v` | public API |
| `format.v` | Java-compatible number formatting + printf |
| `cmd/vjvm` | CLI runner |

## Testing

```
v test .          # unit tests (parser, values, UTF-16, zip, loaders)
v run test/golden # or compile the java/ programs with javac and diff
```

The golden suite compiles `test/java/*.java` with `javac`, runs each with both
`vjvm` and `java`, and compares stdout/stderr/exit codes.

## Known limitations

- No full JVM verifier (structural checks only); hostile hand-crafted
  bytecode may misbehave but can't touch host memory.
- `String.split/matches/replaceAll` use a built-in regex subset (no
  lookahead/groups yet).
- Reflection beyond `Class` basics and `java.lang.invoke` plumbing is out of
  scope; `Unsafe` and friends are rejected with clear errors.
- Java memory model: `volatile`/final-field semantics are plain accesses;
  `sun.misc.Unsafe` atomics are not provided.
- Double.toString uses V's shortest-round-trip digits with Java's notation
  switching; pathological values may differ from HotSpot by formatting
  choices only.
