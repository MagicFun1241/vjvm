module core

import math
import os
import sync
import time

// Engine core. Vm is a thin wrapper around the heap-shared VmState: V copies
// `mut vm Vm` value receivers at method boundaries, so ALL mutable state lives
// behind the inner pointer to stay shared across calls and threads.

pub type NativeFn = fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue

pub type InitHook = fn (mut vm Vm, mut rc &RuntimeClass) !

pub struct VmConfig {
pub mut:
	class_path       []string
	parent           ?&ClassLoader
	verify           bool = true
	// per_loader_namespaces gives each java.lang.ClassLoader instance a
	// private class namespace (default: single global namespace)
	per_loader_namespaces bool
	// pooled_threads routes Thread.start through a cached OS-worker pool
	// instead of spawning a thread per Java thread (default on)
	pooled_threads bool = true
	max_frames       int  = 1024
	max_heap_objects u64  = 1_000_000
	max_threads      int  = 256
	sink_stdout      ?fn (&Vm, string) // capture System.out; default: host stdout
	sink_stderr      ?fn (&Vm, string)
	stdin_hook       ?fn () ?string
}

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
	synth_by_name  map[string]&JdkClass
	regex_cache    map[string]&Regex
	streams        map[u64]&StreamData
	juc_sync       &sync.Mutex
	chm_states     map[u64]&CHMState
	rlock_states   map[u64]&RLockState
	cond_states    map[u64]&CondState
	cdl_states     map[u64]&CDLState
	cf_states      map[u64]&CFState
	proxy_handlers map[u64]ObjectRef
	next_proxy_idx u64
	combo_states   map[u64]&ComboState
	futask_states  map[u64]&FTState
	next_combo_id  u64
	lbq_states     map[u64]&LBQState
	sq_states      map[u64]&SQState
	pbq_states     map[u64]&PBQState
	tpe_states     map[u64]&TPEState
	sem_states     map[u64]&SEMState
	cb_states      map[u64]&CBState
	ex_states      map[u64]&EXState
	rrwl_states    map[u64]&RRWLState
	rw_views       map[u64]&RWView
	aia_states     map[u64]&AIAState
	ara_states     map[u64]&ARAState
	cow_states     map[u64]&COWState
	add_states     map[u64]&ADDState
	upd_states     map[u64]&UPDState
	fj_pools       map[u64]&FJPool
	fj_tasks       map[u64]&FJTState
	fj_worker_by_tid map[u64]&FJWorker
	fj_common      ObjectRef
	box_cache      map[i64]ObjectRef
	bas_states     map[u64]&BASState
	file_streams   map[u64]&FileHandle
	platform_cl    ObjectRef
	sysprops       map[string]string
	shutdown_hooks []ObjectRef
	jnet_handles   map[u64]&JNHandle
	tpool_mu       &sync.Mutex
	tpool_pending  []u64
	tpool_wqueue   &WaitQueue
	tpool_idle     int
	stream_handles map[u64]&StreamBinding
	jnet_stream_sync &sync.RwMutex
	socket_owners  map[u64]ObjectRef
	loaders        map[u64]&ClassLoader
	loader_parent  map[u64]ObjectRef
	next_loader_id u64
	exited         bool
	exit_code      int
}

// new_vm_state builds the runtime state: loads the classpath, creates the
// locks and registries. Builtin registration and the main thread happen
// separately (bootstrap) so registration layers can run in between.
pub fn new_vm_state(config VmConfig) !&Vm {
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
		synth_by_name:  map[string]&JdkClass{}
		juc_sync:       sync.new_mutex()
		chm_states:     map[u64]&CHMState{}
		rlock_states:   map[u64]&RLockState{}
		cond_states:    map[u64]&CondState{}
		cdl_states:     map[u64]&CDLState{}
		cf_states:      map[u64]&CFState{}
		proxy_handlers: map[u64]ObjectRef{}
		combo_states:   map[u64]&ComboState{}
		futask_states:  map[u64]&FTState{}
		lbq_states:     map[u64]&LBQState{}
		sq_states:      map[u64]&SQState{}
		pbq_states:     map[u64]&PBQState{}
		tpe_states:     map[u64]&TPEState{}
		sem_states:     map[u64]&SEMState{}
		cb_states:      map[u64]&CBState{}
		ex_states:      map[u64]&EXState{}
		rrwl_states:    map[u64]&RRWLState{}
		rw_views:       map[u64]&RWView{}
		aia_states:     map[u64]&AIAState{}
		ara_states:     map[u64]&ARAState{}
		cow_states:     map[u64]&COWState{}
		add_states:     map[u64]&ADDState{}
		upd_states:     map[u64]&UPDState{}
		fj_pools:       map[u64]&FJPool{}
		fj_tasks:       map[u64]&FJTState{}
		fj_worker_by_tid: map[u64]&FJWorker{}
		fj_common:      ObjectRef{ id: 0 }
		box_cache:      map[i64]ObjectRef{}
		bas_states:     map[u64]&BASState{}
		file_streams:   map[u64]&FileHandle{}
		platform_cl:    ObjectRef{ id: 0 }
		sysprops:       map[string]string{}
		shutdown_hooks: []ObjectRef{}
		jnet_handles:   map[u64]&JNHandle{}
		tpool_mu:       sync.new_mutex()
		tpool_wqueue:   &WaitQueue{}
		stream_handles: map[u64]&StreamBinding{}
		jnet_stream_sync: sync.new_rwmutex()
		socket_owners:  map[u64]ObjectRef{}
		loaders:        map[u64]&ClassLoader{}
		loader_parent:  map[u64]ObjectRef{}
		next_loader_id: 1
		stopwatch:      time.new_stopwatch(time.StopWatchOptions{})
	}
	return &Vm{ inner: inner }
}

// bootstrap allocates the main java/lang/Thread instance and its state.
// Must run after builtin registration (it resolves java/lang/Thread).
pub fn bootstrap(mut vm Vm) ! {
	tref := vm.alloc_instance('java/lang/Thread', 0)!
	ts := vm.new_thread_state(tref)!
	vm.inner.main_thread = ts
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
	mut cargs := args
	if t.m.access & acc_static == 0 {
		if args.len == 0 {
			return VmError{ kind: .runtime, message: 'instance method ${class_name}.${method} invoked without receiver', offset: -1 }
		}
		recv = args[0].ref
		cargs = args[1..]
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
	return VmError{ kind: .runtime, message: 'method not found on ${o.class_name}: ${name}/${args.len} args', offset: -1 }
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

pub fn (mut vm Vm) join_user_threads() {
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

// --------------------------------------------------------------------------
// Value bridge (shared with the jdk builtin layers and indy)
// --------------------------------------------------------------------------
// unbox returns the wrapped primitive of a boxed value (Integer/Double/...)
// or the reference itself for non-box objects.
pub fn (mut vm Vm) unbox(r ObjectRef) !JavaValue {
	o := vm.heap(r)!
	if o.kind == .instance && o.slots.len == 1 {
		return o.slots[0]
	}
	return reference_value(r)
}

// --------------------------------------------------------------------------
// Value-to-Java-string and hash helpers (shared with indy + collections)
// --------------------------------------------------------------------------

// java_tostring_value calls toString() and returns the V string.
pub fn (mut vm Vm) java_tostring_value(r ObjectRef, mut ts &ThreadState) !string {
	o := vm.heap(r)!
	if o.kind == .string {
		return units_to_string(o.units)
	}
	if o.kind == .class_mirror {
		return class_dotted(o.mirror_of)
	}
	r2 := vm.invoke_virtual_dispatch(r, o.class_name, none, 'toString', '()Ljava/lang/String;', []JavaValue{}, mut ts) or {
		return '${o.class_name}@${r.id:x}'
	}
	if is_null(r2) {
		return 'null'
	}
	return vm.string_of_ref(r2.ref)
}

// java_hash_value computes Objects.hashCode semantics per descriptor.
pub fn (mut vm Vm) java_hash_value(desc string, v JavaValue, mut ts &ThreadState) !i64 {
	if v.kind == .reference {
		if is_null(v) {
			return 0
		}
		o := vm.heap(v.ref)!
		r2 := vm.invoke_virtual_dispatch(v.ref, o.class_name, none, 'hashCode', '()I', []JavaValue{}, mut ts) or {
			return jint(v.ref.id)
		}
		return r2.i
	}
	match desc[0] {
		`J` { return jint(v.i ^ i64(u32(u64(v.i) >> 32))) }
		`F` { return jint(i64(math.f32_bits(f32(v.f)))) }
		`D` { return jint(i64(u64(math.f64_bits(v.f)) ^ u32(u64(math.f64_bits(v.f)) >> 32))) }
		else { return jint(v.i) }
	}
}

// component_equals implements Objects.equals semantics per descriptor.
pub fn (mut vm Vm) component_equals(desc string, a JavaValue, b JavaValue, mut ts &ThreadState) !bool {
	if a.kind == .reference {
		if a.ref.id == 0 && b.ref.id == 0 {
			return true
		}
		if a.ref.id == 0 || b.ref.id == 0 {
			return false
		}
		if a.ref.id == b.ref.id {
			return true
		}
		o := vm.heap(a.ref)!
		r := vm.invoke_virtual_dispatch(a.ref, o.class_name, none, 'equals', '(Ljava/lang/Object;)Z', [b], mut ts) or {
			return a.ref.id == b.ref.id
		}
		return r.i != 0
	}
	match desc[0] {
		`F` {
			ba := math.f32_bits(f32(a.f))
			bb := math.f32_bits(f32(b.f))
			return ba == bb
		}
		`D` {
			ba := math.f64_bits(a.f)
			bb := math.f64_bits(b.f)
			return ba == bb
		}
		else { return a.i == b.i }
	}
}

pub fn class_dotted(name string) string {
	return name.replace('/', '.')
}
