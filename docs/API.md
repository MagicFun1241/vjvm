# vjvm library API

The embedding surface lives in the `vjvm` root module (`vm.v`, `aliases.v`).
The engine submodules (`vjvm.core`, `vjvm.jdk`) are documented in the main
[README](../README.md#architecture); this page covers what hosts consume.

## Configuration and lifecycle

```v
pub struct VmConfig {
pub mut:
	class_path            []string          // dirs and .jar files
	parent                ?&ClassLoader     // delegation chain
	verify                bool = true       // structural + type-state verification
	per_loader_namespaces bool              // private namespace per java.lang.ClassLoader instance
	max_frames            int  = 1024       // Java stack depth -> StackOverflowError
	max_heap_objects      u64  = 1_000_000
	max_threads           int  = 256
	sink_stdout           ?fn (&Vm, string) // capture System.out
	sink_stderr           ?fn (&Vm, string)
	stdin_hook            ?fn () ?string
}

pub fn new_vm(config VmConfig) !&Vm
```

```v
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

## Error model

Every failure is a `VmError` (implements V's `IError`) with a kind:
`.format`, `.verification`, `.linkage`, `.runtime`, `.unsupported`,
`.native`, `.io`, `.exit`. Uncaught Java exceptions surface as
`VmError{kind: .uncaught, exception: ?ObjectRef}` — inspect via
`vm.call_method(exc, 'getMessage', [])` or render with
`vm.print_exception(ref)`.

## Native methods

Host code supplies Java `native` implementations:

```v
vm.register_native('com/foo/Glue', 'compute', '(II)I',
	fn (vm &vjvm.Vm, ctx &vjvm.NativeContext, args []vjvm.JavaValue) !vjvm.JavaValue {
		return vjvm.int_value(args[0].i + args[1].i)
	})
```

`NativeContext` carries the thread, receiver and the Java stack snapshot.
Instance-method natives read the receiver from `ctx.receiver`; parameters
arrive in `args`.

## Registering JDK classes

Synthesized Java classes register through one declarative call — shape,
natives and static prefill together (`core/registry.v`):

```v
vm.register_jdk_class(
	name:    'java/lang/Integer'
	super_c: 'java/lang/Number'
	ifaces:  ['java/lang/Comparable']
	fields:  [jdk_field('value', 'I')]
	statics: { 'MAX_VALUE': int_value(2147483647) }
	methods: [
		jdk_method('valueOf', '(I)Ljava/lang/Integer;',
			fn (vm &core.Vm, _ctx &core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return alloc_box(mut vm, 'java/lang/Integer', args[0])
			}),
	]
)
```

Classes build lazily at first resolution; `statics` apply at class
initialization (use the `init` hook for statics that allocate, e.g.
`System.out`). `vm.register_native` remains the low-level escape hatch for
loop-generated registrations.
