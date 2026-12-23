# vjvm

**An embeddable Java 17 runtime written in pure V.**

vjvm executes javac-compiled bytecode directly — no JVM
is installed, licensed, or invoked at runtime.

## Capabilities

- **Complete instruction set** — the full JVM opcode set over Java 17
  classfiles (majors 45–61), including `invokedynamic` call sites.
- **Spec-shaped verification** — structural checks plus a StackMapTable
  type-state dataflow pass (JVMS §4.10.1): merge-frame continuation,
  uninitialized-reference tracking, handler frames.
- **Real threading** — 1:1 OS threads; recursive per-object monitors;
  `Object.wait/notify`; class initialization per the JVMS 5.5 state machine.
- **UTF-16 strings as objects** — interning per JVMS 5.1; conversion to host
  strings happens only at the embedding boundary.
- **Synthesized JDK** — `java.lang`, collections, concurrency utilities,
  reflection, streams and `java.util.regex` are provided as V-implemented
  class shapes registered through a declarative API; no OpenJDK code is used.
- **Host extension point** — application code can supply `native` methods to
  bridge into host functionality.

## Quick start

### As a library (V)

```v
import vjvm

mut cfg := vjvm.VmConfig{
	class_path: ['out/production/classes']
}
vm := vjvm.new_vm(cfg)!
vm.invoke_main('com/example/Main', ['arg1', 'arg2'])!
```

### As a CLI

```
# point VMODULES at the parent of the repo so `import vjvm` resolves
VMODULES=$(dirname $(pwd)) v run cmd/vjvm/main.v -cp test/classes Hello
```

`javac` (JDK 17+) is required only to produce class files; vjvm itself never
touches a JVM.

### From Go

Go bindings live in the separate package [`go/vjvm`](go/vjvm/README.md)
(C-ABI shared library; pure-Go loader on Windows, cgo `dlopen` elsewhere).

## Java platform coverage

Support level per platform area, verified against real Java output
(byte-compared golden suite):

| Area | Level | Notes |
|---|---|---|
| Instruction set & classfile (majors 45–61) | Full | all constant-pool tags, MUTF-8, records, StackMapTable |
| Verification | Full | structural + type-state dataflow (JVMS §4.10.1), toggle via config |
| Exceptions | Full | throw/catch/finally, chaining, implicit exceptions, `StackOverflowError` as a Java object |
| `java.lang` core | Full | Object/Class/Throwable hierarchy, String/StringBuilder/StringBuffer, Math/StrictMath, wrapper classes, Enum machinery (`values`/`valueOf`/ordinals) |
| String formatting | Full | `String.format`/`printf`, Java-compatible number formatting |
| Collections | Partial | `ArrayList`, `HashMap`, `HashSet`, iterators, `Objects`/`Arrays` utilities, `Collections.sort` with `Comparable`/`Comparator`, `PriorityQueue`; no TreeMap/TreeSet/LinkedList/ArrayDeque |
| Threads & monitors | Full | `Thread` lifecycle, `synchronized`, `Object.wait/notify`, `Thread.State`, interrupt/daemon, `LockSupport` park/unpark |
| `java.util.concurrent` | Full | executors (`Executors`, `ThreadPoolExecutor`, `ScheduledExecutorService`, `FutureTask`, `ThreadFactory`), blocking queues (`Linked/ArrayBlockingQueue`, `LinkedBlockingDeque`, `SynchronousQueue`, `PriorityBlockingQueue`), synchronizers (`Semaphore`, `CyclicBarrier`, `Exchanger`, `ReentrantReadWriteLock`), full `CompletableFuture` (combinators, `handle`/`exceptionally`, `allOf`/`anyOf`, timeouts), `ConcurrentHashMap`, `CopyOnWriteArrayList`/`Set`, `ConcurrentLinkedQueue`, adders, atomic arrays/updaters/markable/stamped, `ThreadLocalRandom`, work-stealing `ForkJoinPool` with `RecursiveTask`/`RecursiveAction`; deferred: `ConcurrentSkipListMap`/`Set`, `DelayQueue`, `LinkedTransferQueue`, `Phaser`, `ManagedBlocker` |
| Reflection & annotations | Full | Method/Field/Constructor/Modifier, `Method.invoke`, runtime annotation read-back, `java.lang.reflect.Proxy` (`InvocationHandler` dispatch), `java.lang.reflect.Array` |
| Lambdas & method refs | Full | `LambdaMetafactory` (static, instance-captured, constructor refs), `StringConcatFactory`, `ObjectMethods` (records) |
| Streams | Full | lazy `Stream`/`IntStream`/`LongStream`/`DoubleStream`, `Optional` family, `Collectors` |
| Regex | Full | `java.util.regex` `Pattern`/`Matcher` over a backtracking UTF-16 engine (`core/regex.v`) |
| Classloading | Partial | classpath dirs/JARs (hand-rolled ZIP reader), parent delegation, `defineClass`; opt-in per-loader namespaces behind `per_loader_namespaces` config |
| `java.io` | Partial | `System` streams, `PrintStream`, `InputStream`; host stdin/stdout sinks |
| XML (host side) | Full | built-in well-formedness parser (`core/xml.v`) for plugin-descriptor documents — exposed to the host, not as `javax.xml` |

Deferred scope: AWT/Swing, `java.text` date formatting, NIO.2 file API,
`ForkJoinPool`/`ThreadPoolExecutor`, JPMS modules, `sun.misc.Unsafe` and
friends (rejected with clear errors).

## Library API

The embedding surface — `VmConfig`, lifecycle, invocation, the value
bridge, the `VmError` model, native-method and JDK-class registration — is
documented in [`docs/API.md`](docs/API.md).

## Architecture

The module is a three-layer package tree with no import cycles: the `vjvm`
root is a thin facade re-exporting the engine, `vjvm.core` is the
interpreter, and `vjvm.jdk` registers the synthesized JDK builtins.

### Design notes

- **Values**: `JavaValue` is a tagged union (i64/f64/ObjectRef). long/double
  occupy two frame slots (JVM category 2). Java strings are stored as UTF-16
  `[]u16`; lone surrogates survive inside Java-land.
- **Heap**: `map[u64]&HeapObject` with opaque `ObjectRef{id}` handles.
  Objects use declared slot layouts per class (index-based, race-free across
  threads). Boehm GC reclaims unreachable objects; references never move.
- **Concurrency**: side tables (`core/juc.v`) hold per-object lock/latch/
  future state; blocking waits use per-waiter channels; async futures run on
  detached threads.
- **invokedynamic**: call sites bootstrap lazily and cache per BCI.

## Quality gates

```
v test .             # unit tests: classfile parser, values, UTF-16, zip, XML
v run test/golden.v  # golden suite: byte-compares vjvm vs java output (needs javac)
v run test/loader_check.v  # per-loader namespace isolation checks
```

The golden suite compiles `test/java/*.java` with `javac`, runs each program
under both `vjvm` and the reference `java` implementation, and requires
identical stdout and exit codes (currently 25 programs, including
concurrency and proxy fixtures). The C-ABI library additionally carries an
end-to-end Go test suite (`go/vjvm`).

## Known limitations

- Reflection beyond the listed surface (generic type metadata,
  `MethodHandles.Lookup` plumbing) is out of scope; `Unsafe` is rejected
  with clear errors.
- j.u.c divergences (semantics preserved, mechanics simplified): async
  stages and executors accept any `Executor` and may run inline or on
  detached threads; `LongAdder`/`DoubleAdder` use a single cell (no
  striping); `ConcurrentLinkedQueue` is mutex-guarded, not lock-free;
  `ForkJoinPool` deques are mutex-based work-stealing with a bounded
  helping pass; scheduled fixed-rate tasks drift under load; thread
  factories are recorded but worker creation is internal.
- Java memory model: `volatile`/final-field semantics are plain accesses.
- Per-loader namespaces do not track a defining loader on every
  reflection/`Class` lookup path; object-class dispatch and CP resolution
  are loader-precise, name-only lookups are global-first.
- `Double.toString` uses shortest-round-trip digits with Java's notation
  switching; pathological values may differ from HotSpot by formatting
  choices only.
