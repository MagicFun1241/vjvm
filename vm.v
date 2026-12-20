module vjvm

import os
import sync
import time

// Public API surface. Vm is the embeddable runtime; all state is reachable
// from it and all cross-thread access is guarded by per-region locks.

pub type NativeFn = fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue

pub type InitHook = fn (mut vm Vm, mut rc &RuntimeClass) !

pub struct VmConfig {
pub mut:
	class_path       []string
	parent           ?&ClassLoader
	verify           bool = true
	max_frames       int  = 1024
	max_heap_objects u64  = 1_000_000
	max_threads      int  = 256
	sink_stdout      ?fn (&Vm, string) // capture System.out; default: host stdout
	sink_stderr      ?fn (&Vm, string)
	stdin_hook       ?fn () ?string
}

// Vm is a thin wrapper around the heap-shared VmState: V copies `mut vm Vm`
// value receivers at method boundaries, so ALL mutable state lives behind the
// inner pointer to stay shared across calls and threads.
pub struct Vm {
pub mut:
	inner &VmState
}

pub struct VmState {
pub mut:
	config         VmConfig
	loader         &ClassLoader
	heap_sync      &sync.RwMutex
	objects        map[u64]&HeapObject
	next_object    u64
	intern_sync    &sync.Mutex
	interned       map[string]ObjectRef
	classes_sync   &sync.RwMutex
	classes        map[string]&RuntimeClass
	natives_sync   &sync.Mutex
	natives        map[string]NativeFn
	init_hooks     map[string]InitHook
	call_sites     map[string]&CallSite
	callsites_sync &sync.Mutex
	monitors_sync  &sync.Mutex
	monitors       map[u64]&Monitor
	threads_sync   &sync.Mutex
	threads        map[u64]&ThreadState
	thread_by_ref  map[u64]&ThreadState
	next_thread_id u64
	main_thread    &ThreadState
	rand_state     u64
	stopwatch      time.StopWatch
	synth_classes  map[string]string // name -> super ('' for Object)
	synth_fields   map[string][]SynthField
	synths_built   map[string]bool
	exited         bool
	exit_code      int
}

// new_vm builds a Vm: loads the classpath, registers builtins, creates the main thread state.
pub fn new_vm(config VmConfig) !&Vm {
	loader := new_loader(config.class_path)!
	inner := &VmState{
		main_thread:    unsafe { nil }
		config:         config
		loader:         loader
		heap_sync:      sync.new_rwmutex()
		objects:        map[u64]&HeapObject{}
		next_object:    1
		intern_sync:    sync.new_mutex()
		interned:       map[string]ObjectRef{}
		classes_sync:   sync.new_rwmutex()
		classes:        map[string]&RuntimeClass{}
		natives_sync:   sync.new_mutex()
		natives:        map[string]NativeFn{}
		init_hooks:     map[string]InitHook{}
		call_sites:     map[string]&CallSite{}
		callsites_sync: sync.new_mutex()
		monitors_sync:  sync.new_mutex()
		monitors:       map[u64]&Monitor{}
		threads_sync:   sync.new_mutex()
		threads:        map[u64]&ThreadState{}
		thread_by_ref:  map[u64]&ThreadState{}
		next_thread_id: 1
		synth_classes:  synth_class_set()
		synth_fields:   map[string][]SynthField{}
		synths_built:   map[string]bool{}
		stopwatch:      time.new_stopwatch(time.StopWatchOptions{})
	}
	mut vm := &Vm{ inner: inner }
	vm.register_builtins_core()!
	vm.register_builtins_string()!
	vm.register_builtins_collections()!
	tref := vm.alloc_instance('java/lang/Thread', 0)!
	ts := vm.new_thread_state(tref)!
	vm.inner.main_thread = ts
	return vm
}

// --------------------------------------------------------------------------
// Invocation API
// --------------------------------------------------------------------------

// invoke calls a method by name. Static methods take args directly; instance
// methods take the receiver as args[0]. Falls back to the natives registry
// when no bytecode method exists.
pub fn (mut vm Vm) invoke(class_name string, method string, desc string, args []JavaValue) !JavaValue {
	rc := vm.resolve_class(class_name)!
	mut t := MethodTarget{ rc: unsafe { nil }, m: unsafe { nil } }
	mut have := false
	if mt := vm.resolve_static_method(rc, method, desc) {
		t = mt
		have = true
	}
	if !have {
		if mt := vm.resolve_method(rc, method, desc) {
			t = mt
			have = true
		}
	}
	if !have {
		if nf := vm.lookup_native_chain(rc, method, desc) {
			mut ts := vm.inner.main_thread
			mut ctx := vm.native_context(mut ts, null_ref)
			return nf(mut vm, mut ctx, args) or { return normalize_uncaught(err) }
		}
		return VmError{ kind: .linkage, message: 'method not found: ${class_name}.${method}${desc}', offset: -1 }
	}
	mut recv := null_ref
	cargs := if t.m.access & acc_static == 0 {
		if args.len == 0 {
			return VmError{ kind: .runtime, message: 'instance method ${class_name}.${method} invoked without receiver', offset: -1 }
		}
		args[1..]
	} else {
		args
	}
	mut ts := vm.inner.main_thread
	r := vm.call_target(t, recv, cargs, mut ts) or { return normalize_uncaught(err) }
	return r
}

// invoke_main runs `public static void main(String[])`, waits for non-daemon
// threads, and surfaces System.exit as an .exit error carrying the code.
pub fn (mut vm Vm) invoke_main(class_name string, args []string) ! {
	mut rc := vm.resolve_class(class_name.replace('.', '/'))!
	t := vm.resolve_static_method(rc, 'main', '([Ljava/lang/String;)V') or {
		return VmError{ kind: .linkage, message: 'no main([Ljava/lang/String;)V in ${class_name}', offset: -1 }
	}
	vm.ensure_initialized(mut rc, mut vm.inner.main_thread)!
	arr := vm.alloc_array(.reference, 'Ljava/lang/String;', args.len)!
	mut o := vm.heap(arr)!
	for i, a in args {
		o.arr[i] = reference_value(vm.intern_units(string_to_units(a))!)
	}
	mut ts := vm.inner.main_thread
	vm.call_target(t, null_ref, [reference_value(arr)], mut ts) or {
		return normalize_uncaught(err)
	}
	vm.join_user_threads()
	if vm.inner.exited {
		return VmError{ kind: .exit, message: 'System.exit(${vm.inner.exit_code})', exit_code: vm.inner.exit_code, offset: -1 }
	}
}

// call_method invokes a method on an object by name, matching by name and
// argument count (first match in the class chain).
pub fn (mut vm Vm) call_method(r ObjectRef, name string, args []JavaValue) !JavaValue {
	o := vm.heap(r)!
	rc := vm.resolve_class(o.class_name)!
	if found := vm.find_callable_by_arity(rc, name, args.len) {
		mut ts := vm.inner.main_thread
		return vm.call_target(found, r, args, mut ts) or { return normalize_uncaught(err) }
	}
	// native fallback
	if nf := vm.lookup_native_chain_arity(rc, name, args.len) {
		mut ts := vm.inner.main_thread
		mut ctx := vm.native_context(mut ts, r)
		return nf(mut vm, mut ctx, args) or { return normalize_uncaught(err) }
	}
	return VmError{ kind: .linkage, message: 'method not found on ${o.class_name}: ${name}/${args.len} args', offset: -1 }
}

// find_callable_by_arity resolves the first name+arg-count match in the class
// chain (used by the arity-based public API entry).
fn (mut vm Vm) find_callable_by_arity(rc &RuntimeClass, name string, arg_count int) ?MethodTarget {
	for _, mm in rc.methods_by_key {
		if mm.name == name && mm.desc.args.len == arg_count {
			return MethodTarget{ rc: rc, m: mm }
		}
	}
	if s := rc.superc {
		return vm.find_callable_by_arity(s, name, arg_count)
	}
	return none
}

// --------------------------------------------------------------------------
// Value bridge helpers
// --------------------------------------------------------------------------

pub fn (mut vm Vm) make_string(s string) !JavaValue {
	return reference_value(vm.intern_units(string_to_units(s))!)
}

// string_of converts a JavaValue holding a String to a V string.
pub fn (vm &Vm) string_of(v JavaValue) !string {
	if is_null(v) {
		return VmError{ kind: .runtime, message: 'string_of on null', offset: -1 }
	}
	return vm.string_of_ref(v.ref)
}

// get_static reads a static field by name (triggers class init).
pub fn (mut vm Vm) get_static(class_name string, field string) !JavaValue {
	mut rc := vm.resolve_class(class_name)!
	for i, e in rc.static_layout {
		if e.name == field {
			vm.ensure_initialized(mut rc, mut vm.inner.main_thread)!
			return rc.statics[i]
		}
	}
	return VmError{ kind: .linkage, message: 'static field not found: ${class_name}.${field}', offset: -1 }
}

// set_static writes a static field by name (triggers class init).
pub fn (mut vm Vm) set_static(class_name string, field string, v JavaValue) ! {
	mut rc := vm.resolve_class(class_name)!
	for i, e in rc.static_layout {
		if e.name == field {
			vm.ensure_initialized(mut rc, mut vm.inner.main_thread)!
			rc.statics[i] = v
			return
		}
	}
	return VmError{ kind: .linkage, message: 'static field not found: ${class_name}.${field}', offset: -1 }
}

// class_of returns the runtime class name behind an ObjectRef.
pub fn (vm &Vm) class_of(r ObjectRef) !string {
	o := vm.heap(r)!
	return o.class_name
}

// --------------------------------------------------------------------------
// Host output sinks
// --------------------------------------------------------------------------

pub fn (mut vm Vm) write_stdout(s string) {
	if sink := vm.inner.config.sink_stdout {
		sink(vm, s)
	} else {
		print(s)
	}
}

// write_stderr routes to sink_stderr or the host stderr.
pub fn (mut vm Vm) write_stderr(s string) {
	if sink := vm.inner.config.sink_stderr {
		sink(vm, s)
	} else {
		eprint(s)
	}
}

// read_line_stdin reads via stdin_hook or the host stdin.
pub fn (mut vm Vm) read_line_stdin() ?string {
	if hook := vm.inner.config.stdin_hook {
		return hook()
	}
	line := os.get_line()
	return line
}

// --------------------------------------------------------------------------
// JVM exit semantics
// --------------------------------------------------------------------------

// print_exception prints an uncaught Java exception to stderr (host format).
pub fn (mut vm Vm) print_exception(r ObjectRef) {
	o := vm.heap(r) or { return }
	dotted := o.class_name.replace('/', '.')
	mut msg := dotted
	mut detail := ''
	rc := vm.resolve_class(o.class_name) or { return }
	if slot := rc.field_slot['detailMessage:Ljava/lang/String;'] {
		if slot < o.slots.len && !is_null(o.slots[slot]) {
			detail = vm.string_of_ref(o.slots[slot].ref) or { '' }
		}
	}
	if detail.len > 0 {
		msg = '${msg}: ${detail}'
	}
	vm.write_stderr('Exception in thread "main" ${msg}\n')
	if trace := o.trace {
		for i := trace.len - 1; i >= 0; i-- {
			f := trace[i]
			mut at := '${f.class}.${f.method}'
			mut line := ''
			if f.line > 0 {
				line = ':${f.line}'
			}
			at = '${at}(${f.class[file_name_start(f.class)..]}.java${line})'
			vm.write_stderr('\tat ${at.replace('/', '.')}\n')
		}
	}
}

fn file_name_start(class_name string) int {
	for i := class_name.len - 1; i >= 0; i-- {
		if class_name[i] == `/` {
			return i + 1
		}
	}
	return 0
}

// system_exit records the JVM exit code (JVMS exit semantics).
pub fn (mut vm Vm) system_exit(code int) {
	vm.inner.exited = true
	vm.inner.exit_code = code
}

fn (mut vm Vm) join_user_threads() {
	for {
		mut alive := false
		vm.inner.threads_sync.lock()
		for _, t in vm.inner.threads {
			if t.terminated || t.daemon || t.id == vm.inner.main_thread.id {
				continue
			}
			if t.started && !t.terminated {
				alive = true
			}
		}
		vm.inner.threads_sync.unlock()
		if !alive {
			return
		}
		time.sleep(5 * time.millisecond)
	}
}

// lookup_native_chain_arity / native_context live in exec.v; call_method and
// invoke use them directly.
