module capi

import vjvm
import vjvm.core
import sync

// Flat C-ABI exports over the vjvm embedder API, for consumption from Go
// (LazyDLL/dlsym), Python (ctypes) or any language that can call C.
//
// Conventions:
// - vjvm_new_vm returns an opaque handle; every operation takes it
// - functions returning `&u8` return a NUL-terminated buffer that stays
//   valid until the next call on the same VM (reused in place)
// - fallible operations return an i32 status:
//   0 ok, 1 System.exit, 2 uncaught Java exception, 3 other error, -1 misuse

pub const capi_version = 'vjvm-capi 0.1.0'

pub const status_ok = i32(0)
pub const status_exit = i32(1)
pub const status_uncaught = i32(2)
pub const status_error = i32(3)
pub const status_misuse = i32(-1)

pub const tag_void = i32(0)
pub const tag_int = i32(1) // int/short/byte/boolean/char (payload in i)
pub const tag_long = i32(2)
pub const tag_double = i32(3) // double/float (payload in f)
pub const tag_ref = i32(4)

pub struct CapValue {
pub mut:
	tag i32
	i   i64
	f   f64
	ref u64
}

@[heap]
pub struct NulBuf {
pub mut:
	ptr &u8 = unsafe { nil }
	cap int
}

@[heap]
pub struct CapVm {
pub mut:
	vm     &vjvm.Vm    = unsafe { nil }
	mu     &sync.Mutex = unsafe { nil }
	stdout []u8
	errbuf []u8
	out    NulBuf
	errn   NulBuf
	exit   i32
}

__global cap_mu = sync.new_mutex()
__global cap_vms = map[u64]&CapVm{}
__global cap_next = u64(1)

// to_nul copies a V string into a fresh NUL-terminated heap buffer.
fn to_nul(s string) &u8 {
	mut b := []u8{len: s.len + 1}
	for i, c in s.bytes() {
		b[i] = c
	}
	b[s.len] = 0
	return unsafe { &b[0] }
}

// nul_set writes bytes (+ NUL) into a reusable heap buffer, growing it when
// needed and freeing the old one.
fn (mut nb NulBuf) nul_set(bytes []u8) &u8 {
	need := bytes.len + 1
	if nb.ptr == unsafe { nil } || nb.cap < need {
		if nb.ptr != unsafe { nil } {
			unsafe {
				free(nb.ptr)
			}
		}
		nb.ptr = unsafe { &u8(vcalloc(need)) }
		nb.cap = need
	}
	mut i := 0
	for b in bytes {
		unsafe {
			nb.ptr[i] = b
		}
		i++
	}
	unsafe {
		nb.ptr[i] = 0
	}
	return nb.ptr
}

// cv_of returns the state for a handle. A &CapVm obtained from a FUNCTION
// result is mutable-through in V (unlike pointer params).
fn cv_of(h u64) !&CapVm {
	cap_mu.lock()
	defer {
		cap_mu.unlock()
	}
	mut cv := cap_vms[h] or {
		return core.VmError{ kind: .runtime, message: 'unknown vm handle ${h}', offset: -1 }
	}
	return cv
}

fn cap_set_err(vmh &CapVm, msg string) {
	mut cv := unsafe { vmh }
	cv.errbuf = msg.bytes()
	cv.errn.nul_set(cv.errbuf)
}

// uncaught_message renders an uncaught exception as 'Class: detail'.
fn uncaught_message(mut vm vjvm.Vm, exc core.ObjectRef) string {
	cls := vm.class_of(exc) or { return '?' }
	mut msg := cls.replace('/', '.')
	dm := vm.call_method(exc, 'getMessage', []) or { core.null_value() }
	if !core.is_null(dm) {
		detail := vm.string_of(dm) or { '' }
		if detail != '' {
			msg += ': ' + detail
		}
	}
	return msg
}

// invoke_err_status converts an invoke error into a status code.
fn invoke_err_status(cv &CapVm, err IError) i32 {
	mut c := unsafe { cv }
	if err is vjvm.VmError {
		if err.kind == .exit {
			c.exit = i32(err.exit_code)
			cap_set_err(cv, err.message)
			return status_exit
		}
		if err.kind == .uncaught {
			mut detail := err.message
			if exc := err.exception {
				detail = uncaught_message(mut cv.vm, exc)
			}
			cap_set_err(cv, detail)
			return status_uncaught
		}
	}
	cap_set_err(cv, '${err}')
	return status_error
}

// --------------------------------------------------------------------------
// Lifecycle
// --------------------------------------------------------------------------

@[export: 'vjvm_version']
@[unsafe]
fn vjvm_version() &u8 {
	return to_nul(capi_version)
}

// cp_blob is a NUL-separated list of classpath entries.
@[export: 'vjvm_new_vm']
fn vjvm_new_vm(cp_count i32, cp_blob &u8) u64 {
	mut paths := []string{}
	if cp_count > 0 && cp_blob != unsafe { nil } {
		mut cur := []u8{}
		for {
			c := unsafe { cp_blob[cur.len] }
			if c == 0 {
				paths << cur.bytestr()
				break
			}
			cur << c
		}
	}
	mut cv := &CapVm{
		vm: unsafe { nil }
		mu: sync.new_mutex()
	}
	mut cfg := vjvm.VmConfig{
		class_path: paths
	}
	cfg.sink_stdout = fn [cv] (vm &vjvm.Vm, s string) {
		mut cvs := cv
		cvs.mu.lock()
		defer {
			cv.mu.unlock()
		}
		cvs.stdout << s.bytes()
	}
	cfg.sink_stderr = fn [cv] (vm &vjvm.Vm, s string) {
		mut cvs := cv
		cvs.mu.lock()
		defer {
			cv.mu.unlock()
		}
		cvs.errbuf << s.bytes()
		cvs.errn.nul_set(cvs.errbuf)
	}
	mut vm := vjvm.new_vm(cfg) or {
		return 0
	}
	cv.vm = vm
	mut h := cap_next
	cap_next++
	cap_mu.lock()
	defer {
		cap_mu.unlock()
	}
	cap_vms[h] = cv
	return h
}

@[export: 'vjvm_free_vm']
@[unsafe]
fn vjvm_free_vm(_ &CapVm) {
	// V-side VM state intentionally lives for the process lifetime (like a
	// real JVM); this only signals that the handle must not be reused.
}

// --------------------------------------------------------------------------
// Errors
// --------------------------------------------------------------------------

@[export: 'vjvm_last_error']
@[unsafe]
fn vjvm_last_error(h u64) &u8 {
	mut cv := cv_of(h) or {
		return to_nul('unknown handle')
	}
	cv.mu.lock()
	defer {
		cv.mu.unlock()
	}
	return cv.errn.nul_set(cv.errbuf)
}

@[export: 'vjvm_last_exit_code']
@[unsafe]
fn vjvm_last_exit_code(h u64) i32 {
	mut cv := cv_of(h) or {
		return -1
	}
	cv.mu.lock()
	defer {
		cv.mu.unlock()
	}
	return cv.exit
}

// --------------------------------------------------------------------------
// Program execution
// --------------------------------------------------------------------------

// argv_blob is a NUL-separated list of program arguments.
@[export: 'vjvm_invoke_main']
@[unsafe]
fn vjvm_invoke_main(h u64, class_name &u8, argv_blob &u8) i32 {
	mut cv := cv_of(h) or {
		return status_misuse
	}
	if class_name == unsafe { nil } {
		return status_misuse
	}
	cls := unsafe { class_name.vstring() }
	mut args := []string{}
	if argv_blob != unsafe { nil } {
		all := unsafe { argv_blob.vstring() }
		mut cur := []u8{}
		for b in all.bytes() {
			if b == 0 {
				args << cur.bytestr()
				cur = []u8{}
			} else {
				cur << b
			}
		}
		if cur.len > 0 {
			args << cur.bytestr()
		}
	}
	mut vm := cv.vm
	cv.mu.lock()
	cv.exit = 0
	cv.mu.unlock()
	vm.invoke_main(cls, args) or {
		if err is vjvm.VmError {
			if err.kind == .exit {
				cv.mu.lock()
				cv.exit = i32(err.exit_code)
				cap_set_err(cv, err.message)
				cv.mu.unlock()
				return status_exit
			}
			if err.kind == .uncaught {
				// the exception trace was captured by the stderr sink
				cv.mu.lock()
				cap_set_err(cv, err.message)
				cv.mu.unlock()
				return status_uncaught
			}
		}
		cap_set_err(cv, '${err}')
		return status_error
	}
	return status_ok
}

// --------------------------------------------------------------------------
// Stdout capture
// --------------------------------------------------------------------------

@[export: 'vjvm_take_stdout']
@[unsafe]
fn vjvm_take_stdout(h u64) &u8 {
	mut cv := cv_of(h) or {
		return to_nul('')
	}
	cv.mu.lock()
	defer {
		cv.mu.unlock()
	}
	out := cv.out.nul_set(cv.stdout)
	cv.stdout = []u8{}
	return out
}

// --------------------------------------------------------------------------
// String / object bridge
// --------------------------------------------------------------------------

@[export: 'vjvm_make_string']
@[unsafe]
fn vjvm_make_string(h u64, utf8 &u8) u64 {
	mut cv := cv_of(h) or {
		return 0
	}
	if utf8 == unsafe { nil } {
		return 0
	}
	s := unsafe { utf8.vstring() }
	mut vm := cv.vm
	v := vm.make_string(s) or {
		return 0
	}
	return v.ref.id
}

@[export: 'vjvm_string_of']
@[unsafe]
fn vjvm_string_of(h u64, ref u64) &u8 {
	mut cv := cv_of(h) or {
		return to_nul('')
	}
	mut vm := cv.vm
	v := vm.string_of(core.reference_value(core.ObjectRef{ id: ref })) or {
		return to_nul('')
	}
	return to_nul(v)
}

// --------------------------------------------------------------------------
// Static calls and static field reads
// --------------------------------------------------------------------------

fn capval_to_java(v &CapValue) core.JavaValue {
	match v.tag {
		tag_int { return core.int_value_i64(v.i) }
		tag_long { return core.long_value(v.i) }
		tag_double { return core.double_value(v.f) }
		tag_ref {
			if v.ref == 0 {
				return core.null_value()
			}
			return core.reference_value(core.ObjectRef{ id: v.ref })
		}
		else { return core.void_value() }
	}
}

fn java_to_capval(r core.JavaValue) CapValue {
	match r.kind {
		.long { return CapValue{ tag: tag_long, i: r.i } }
		.double { return CapValue{ tag: tag_double, f: r.f } }
		.float { return CapValue{ tag: tag_double, f: r.f } }
		.reference {
			if core.is_null(r) {
				return CapValue{ tag: tag_ref, ref: u64(0) }
			}
			return CapValue{ tag: tag_ref, ref: r.ref.id }
		}
		.void { return CapValue{ tag: tag_void } }
		else { return CapValue{ tag: tag_int, i: r.i } }
	}
}

@[export: 'vjvm_call_static']
@[unsafe]
fn vjvm_call_static(h u64, cls &u8, method &u8, desc &u8, args &CapValue, n i32, result &CapValue) i32 {
	mut cv := cv_of(h) or {
		return status_misuse
	}
	if cv == unsafe { nil } || cls == unsafe { nil } || method == unsafe { nil }
		|| desc == unsafe { nil } || (n > 0 && args == unsafe { nil }) {
		return status_misuse
	}
	class_name := unsafe { cls.vstring() }
	mname := unsafe { method.vstring() }
	mdesc := unsafe { desc.vstring() }
	mut jargs := []core.JavaValue{}
	if n > 0 {
		for i in 0 .. int(n) {
			jargs << capval_to_java(unsafe { &args[i] })
		}
	}
	mut vm := cv.vm
	r := vm.invoke(class_name, mname, mdesc, jargs) or {
		cv.mu.lock()
		st := invoke_err_status(unsafe { cv }, err)
		cv.mu.unlock()
		return st
	}
	cv_out := java_to_capval(r)
	result.tag = cv_out.tag
	result.i = cv_out.i
	result.f = cv_out.f
	result.ref = cv_out.ref
	return status_ok
}

@[export: 'vjvm_get_static']
@[unsafe]
fn vjvm_get_static(h u64, cls &u8, field &u8, result &CapValue) i32 {
	mut cv := cv_of(h) or {
		return status_misuse
	}
	if cv == unsafe { nil } || cls == unsafe { nil } || field == unsafe { nil } {
		return status_misuse
	}
	class_name := unsafe { cls.vstring() }
	fname := unsafe { field.vstring() }
	mut vm := cv.vm
	r := vm.get_static(class_name, fname) or {
		cv.mu.lock()
		st := invoke_err_status(unsafe { cv }, err)
		cv.mu.unlock()
		return st
	}
	cv_out := java_to_capval(r)
	result.tag = cv_out.tag
	result.i = cv_out.i
	result.f = cv_out.f
	result.ref = cv_out.ref
	return status_ok
}
