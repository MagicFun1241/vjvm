module core

// Invocation, exception dispatch and native glue. The interpreter loop
// (interp.v) calls into this file for every invoke and every thrown error.

pub struct FrameSnapshot {
pub mut:
	class  string
	method string
	offset int
	line   int
}

pub struct NativeContext {
pub mut:
	thread   &ThreadState
	receiver ObjectRef
}

pub struct Frame {
pub:
	rc &RuntimeClass
	m  &MethodInfo
pub mut:
	pc       int
	at       int
	sp       int
	locals   []JavaValue
	stack    []JavaValue
	monitors []ObjectRef
	sync_obj ObjectRef
}

// pad_value is the placeholder occupying the second slot of category-2 values.
pub fn pad_value() JavaValue { return JavaValue{ kind: .void } }

@[inline]
fn (mut f Frame) pop() !JavaValue {
	if f.sp == 0 {
		return VmError{ kind: .verification, message: 'operand stack underflow', offset: f.at }
	}
	f.sp--
	return f.stack[f.sp]
}

@[inline]
fn (mut f Frame) pop_cat2() !JavaValue {
	if f.sp < 2 {
		return VmError{ kind: .verification, message: 'operand stack underflow', offset: f.at }
	}
	f.sp -= 2
	return f.stack[f.sp]
}

@[inline]
fn (mut f Frame) push_cat1(v JavaValue) {
	if f.sp >= f.stack.len {
		f.stack << v
		f.sp++
		return
	}
	f.stack[f.sp] = v
	f.sp++
}

@[inline]
fn (mut f Frame) push_cat2(v JavaValue) {
	f.push_cat1(v)
	f.push_cat1(pad_value())
}

@[inline]
fn (mut f Frame) peek() JavaValue {
	if f.sp == 0 {
		return void_value()
	}
	return f.stack[f.sp - 1]
}

@[inline]
fn (f &Frame) cp(idx u16) !Constant {
	if int(idx) >= f.rc.class.constants.len {
		return VmError{ kind: .format, message: 'constant index ${idx} out of range in ${f.rc.name}', offset: f.at }
	}
	return f.rc.class.constants[idx]
}

@[inline]
fn (mut f Frame) r8() !u8 {
	if f.pc >= f.m.code.len {
		return VmError{ kind: .verification, message: 'truncated bytecode', offset: f.at }
	}
	v := f.m.code[f.pc]
	f.pc++
	return v
}

@[inline]
fn (mut f Frame) r16() !u16 {
	a := f.r8()!
	b := f.r8()!
	return (u16(a) << 8) | u16(b)
}

@[inline]
fn (mut f Frame) r32() !u32 {
	a := f.r16()!
	b := f.r16()!
	return (u32(a) << 16) | u32(b)
}

fn line_for(m &MethodInfo, pc int) int {
	mut line := 0
	for l in m.lines {
		if pc >= l.pc {
			line = l.line
		}
	}
	return line
}

// --------------------------------------------------------------------------
// Native registry
// --------------------------------------------------------------------------

pub fn (mut vm Vm) register_native(class_name string, method string, desc string, f NativeFn) {
	vm.inner.natives_sync.lock()
	vm.inner.natives['${class_name}.${method}${desc}'] = f
	// keep the synthetic class declaration in sync so method resolution and
	// reflection see registered natives as real members (declared at the
	// registering class, so a subclass entry shadows a superclass stub)
	if mut c := vm.inner.synth_by_name[class_name] {
		mut dup := false
		for m in c.methods {
			if m.name == method && m.desc == desc {
				dup = true
			}
		}
		if !dup {
			c.methods << JdkMethod{ name: method, desc: desc, f: f }
		}
	}
	vm.inner.natives_sync.unlock()
	// patch an already-materialized class so late registrations take the
	// direct native_fn path too (plain store; equivalent value on races)
	vm.inner.classes_sync.rlock()
	if rc := vm.inner.classes[class_name] {
		if mut m := rc.methods_by_key['${method}:${desc}'] {
			m.native_fn = f
		}
	}
	vm.inner.classes_sync.runlock()
}

// promote_native stores the impl onto a shared MethodInfo. V mutability
// propagation forbids writing through an immutable binding, so this goes
// through an identity pointer cast; the pointee is always heap-shared.
fn promote_native(m &MethodInfo, f NativeFn) {
	unsafe {
		(&MethodInfo(m)).native_fn = f
	}
}

// lookup_native_chain walks the class chain for a registered native.
pub fn (mut vm Vm) lookup_native_chain(rc &RuntimeClass, name string, desc string) ?NativeFn {
	// lock only around the map access per level — recursion while holding
	// natives_sync would deadlock (V Mutex is not recursive)
	vm.inner.natives_sync.lock()
	k := '${rc.name}.${name}${desc}'
	mut found := ?NativeFn(none)
	if k in vm.inner.natives {
		found = vm.inner.natives[k] or { none }
	}
	vm.inner.natives_sync.unlock()
	if nf := found {
		return nf
	}
	if s := rc.superc {
		return vm.lookup_native_chain(s, name, desc)
	}
	return none
}

// lookup_native_chain_arity finds a registered native by name and argument
// count when the exact descriptor is unknown (public API arity dispatch).
pub fn (mut vm Vm) lookup_native_chain_arity(rc &RuntimeClass, name string, arg_count int) ?NativeFn {
	vm.inner.natives_sync.lock()
	prefix := '${rc.name}.${name}('
	mut found := ?NativeFn(none)
	for k, f in vm.inner.natives {
		if !k.starts_with(prefix) {
			continue
		}
		desc := k[prefix.len - 1..]
		if d := parse_method_descriptor(desc) {
			if d.args.len == arg_count {
				found = f
				break
			}
		}
	}
	vm.inner.natives_sync.unlock()
	if f := found {
		return f
	}
	if s := rc.superc {
		return vm.lookup_native_chain_arity(s, name, arg_count)
	}
	return none
}

// native_context builds the NativeContext handed to native methods.
pub fn (mut vm Vm) native_context(mut ts &ThreadState, receiver ObjectRef) NativeContext {
	return NativeContext{ thread: ts, receiver: receiver }
}

fn (mut vm Vm) call_native_fn(nf NativeFn, receiver ObjectRef, args []JavaValue, mut ts &ThreadState) !JavaValue {
	mut ctx := vm.native_context(mut ts, receiver)
	return nf(mut vm, mut ctx, args)
}

// --------------------------------------------------------------------------
// Method invocation
// --------------------------------------------------------------------------

// call_target invokes a resolved method: initializes the declaring class for
// statics, falls back to the natives registry for native/abstract methods,
// packs the frame, and acquires the monitor for synchronized methods.
pub fn (mut vm Vm) call_target(t MethodTarget, receiver ObjectRef, args []JavaValue, mut ts &ThreadState) !JavaValue {
	mut rc := t.rc
	m := t.m
	if m.access & acc_static != 0 {
		vm.ensure_initialized(mut rc, mut ts)!
	}
	if ts.depth >= vm.inner.config.max_frames {
		return vm.throw_java(mut ts, 'java/lang/StackOverflowError', 'stack depth exceeded ${vm.inner.config.max_frames}')
	}
	if m.code.len == 0 {
		return vm.call_method_native(t, receiver, args, mut ts)
	}
	ts.depth++
	defer {
		ts.depth--
	}
	mut locals := []JavaValue{len: m.max_locals, init: void_value()}
	mut slot := 0
	if m.access & acc_static == 0 {
		locals[0] = reference_value(receiver)
		slot = 1
	}
	for i, k in m.desc.arg_kinds {
		if i >= args.len {
			break
		}
		locals[slot] = args[i]
		if is_cat2(k) {
			slot++
			locals[slot] = pad_value()
		}
		slot++
	}
	mut f := Frame{
		rc:     rc
		m:      m
		locals: locals
		stack:  []JavaValue{len: m.max_stack + 8, init: void_value()}
	}
	if m.access & acc_synchronized != 0 {
		target := if m.access & acc_static != 0 { rc.mirror } else { receiver }
		if target.id == 0 {
			return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'synchronized on null receiver')
		}
		vm.monitor_enter(target, mut ts)!
		f.sync_obj = target
	}
	res := vm.execute_frame(mut f, mut ts) or {
		vm.release_frame_monitors(mut f, mut ts)
		if f.sync_obj.id != 0 {
			vm.monitor_exit(f.sync_obj, mut ts) or {}
			f.sync_obj = null_ref
		}
		return err
	}
	if f.sync_obj.id != 0 {
		vm.monitor_exit(f.sync_obj, mut ts) or { return err }
		f.sync_obj = null_ref
	}
	return res
}

// call_method_native invokes a native/abstract method. The declaring
// MethodInfo usually carries the impl directly (JDK shapes fill native_fn at
// registration); the registry chain walk is the fallback and promotes its
// result onto the MethodInfo so later hits skip the lookup.
fn (mut vm Vm) call_method_native(t MethodTarget, receiver ObjectRef, args []JavaValue, mut ts &ThreadState) !JavaValue {
	if nf := t.m.native_fn {
		return vm.call_native_fn(nf, receiver, args, mut ts)
	}
	if nf := vm.lookup_native_chain(t.rc, t.m.name, t.m.descriptor) {
		promote_native(t.m, nf)
		return vm.call_native_fn(nf, receiver, args, mut ts)
	}
	return VmError{
		kind:    .native
		message: 'no implementation for native/abstract method ${t.rc.name}.${t.m.name}${t.m.descriptor}'
		class:   t.rc.name
		method:  t.m.name
		offset:  -1
	}
}

// --------------------------------------------------------------------------
// Resolved-CP caches
// --------------------------------------------------------------------------

// cp_resolved returns the cached resolution for a constant-pool index,
// building it on first use. Entries are published by a single reference
// store; concurrent duplicate fills are benign (equivalent content).
// Resolution failures are never cached — they re-throw per access.
pub fn (mut vm Vm) cp_resolved(mut rc &RuntimeClass, idx u16) !&ResolvedCpEntry {
	if int(idx) >= rc.resolved.len {
		return VmError{ kind: .format, message: 'CP index ${idx} out of range in ${rc.name}', offset: -1 }
	}
	e_hit := rc.resolved[idx]
	if e_hit != unsafe { nil } {
		return e_hit
	}
	c := rc.class.constants[idx]
	mut entry := &ResolvedCpEntry{}
	match c.kind {
		.field {
			target_rc := vm.resolve_class_for(rc.defining_loader, c.cls)!
			ft := vm.resolve_field(target_rc, c.s, c.desc)!
			entry.kind = if ft.is_static {
				CpResolvedKind.static_field
			} else {
				CpResolvedKind.field
			}
			entry.ft = ft
		}
		.method, .interface_method {
			target_rc := vm.resolve_class_for(rc.defining_loader, c.cls)!
			// resolution failure is NOT cached as an error: entry.mt stays
			// none and the dispatch sites apply their native/lambda fallbacks
			if mt := vm.resolve_method(target_rc, c.s, c.desc) {
				entry.mt = mt
			} else {
				if mt2 := vm.resolve_interface_method(target_rc, c.s, c.desc) {
					entry.mt = mt2
				}
			}
			desc := parse_method_descriptor(c.desc)!
			entry.md = desc
			entry.ret_kind = desc.ret_kind
			entry.nrc = target_rc
			entry.name = c.s
			entry.desc = c.desc
			entry.kind = CpResolvedKind.method
		}
		.string {
			entry.kind = CpResolvedKind.string_const
			entry.val = vm.intern_units(c.units)!
		}
		.invoke_dynamic, .dynamic {
			// indy dispatch uses vm.inner.call_sites; the entry carries the parsed
			// descriptor for the type-state verifier
			entry.kind = CpResolvedKind.method
			md := parse_method_descriptor(c.desc)!
			entry.md = md
			entry.ret_kind = md.ret_kind
			entry.name = c.s
			entry.desc = c.desc
		}
		.class {
			entry.kind = CpResolvedKind.class_mirror
			entry.val = vm.class_mirror(c.s)!
		}
		else {
			return VmError{ kind: .unsupported, message: 'CP kind ${c.kind} is not cacheable', offset: -1 }
		}
	}
	rc.resolved[idx] = entry
	return entry
}

// --------------------------------------------------------------------------
// Exception dispatch
// --------------------------------------------------------------------------

// throw_in_frame attempts to handle a Java exception with the current frame's
// exception table. Returns true when handled (interpreter loop continues);
// propagates the error otherwise. Accepts IError because or-blocks surface
// the generic interface.
pub fn (mut vm Vm) throw_in_frame(mut f Frame, err IError, mut ts &ThreadState) !bool {
	if err !is VmError {
		return err
	}
	e := err as VmError
	if !e.is_java() {
		return e
	}
	exc := e.exception or { ObjectRef{ id: 0 } }
	for h in f.m.handlers {
		if f.at >= h.start_pc && f.at < h.end_pc {
			if h.catch_type.len == 0 || vm.ref_is_instance(exc, h.catch_type)! {
				// keep the stack's full allocated length: the interpreter's
				// fast ops index stack[sp] directly and rely on the
				// max_stack+8 invariant (slots above sp are never read)
				f.sp = 0
				f.stack[0] = reference_value(exc)
				f.sp = 1
				f.pc = h.handler_pc
				return true
			}
		}
	}
	vm.release_frame_monitors(mut f, mut ts)
	return false
}

fn (mut vm Vm) release_frame_monitors(mut f Frame, mut ts &ThreadState) {
	for i := f.monitors.len - 1; i >= 0; i-- {
		vm.monitor_exit(f.monitors[i], mut ts) or {}
	}
	f.monitors.clear()
}

// --------------------------------------------------------------------------
// Type checks
// --------------------------------------------------------------------------

pub fn (mut vm Vm) ref_is_instance(r ObjectRef, class_name string) !bool {
	o := vm.heap(r)!
	if o.kind == .class_mirror {
		// Class instances are instances of java/lang/Class only
		return class_name == 'java/lang/Class' || class_name == 'java/lang/Object'
	}
	if o.kind == .array {
		return vm.array_assignable(o.class_name, class_name)
	}
	rc := vm.resolve_class_for(o.def_loader, o.class_name)!
	return vm.rc_is_instance(rc, class_name)
}

// rc_is_instance reports whether rc is (or derives from) target.
pub fn (mut vm Vm) rc_is_instance(rc &RuntimeClass, target string) bool {
	if target.starts_with('[') {
		return vm.array_assignable(rc.name, target) or { false }
	}
	if target == 'java/lang/Object' {
		return true
	}
	if rc.name == target {
		return true
	}
	for ifc in rc.interfaces {
		if vm.iface_isa(ifc, target) {
			return true
		}
	}
	if s := rc.superc {
		return vm.rc_is_instance(s, target)
	}
	return false
}

fn (mut vm Vm) iface_isa(rc &RuntimeClass, target string) bool {
	if rc.name == target {
		return true
	}
	for ifc in rc.interfaces {
		if vm.iface_isa(ifc, target) {
			return true
		}
	}
	return false
}

// array_assignable implements array covariance (JLS 5.2) for
// checkcast/instanceof plus the Object/Cloneable/Serializable catch-alls.
pub fn (mut vm Vm) array_assignable(obj_desc string, target string) !bool {
	if target == 'java/lang/Object' || target == 'java/lang/Cloneable' || target == 'java/io/Serializable' {
		return true
	}
	if !target.starts_with('[') {
		return false
	}
	if obj_desc == target {
		return true
	}
	o_elem := array_element_descriptor(obj_desc)!
	t_elem := array_element_descriptor(target)!
	o_ref := o_elem[0] == `L` || o_elem[0] == `[`
	t_ref := t_elem[0] == `L` || t_elem[0] == `[`
	if !o_ref || !t_ref {
		return o_elem == t_elem
	}
	if o_elem[0] == `[` && t_elem[0] == `[` {
		return vm.array_assignable(o_elem, t_elem)!
	}
	if t_elem[0] == `[` {
		return false // obj elem is L-type, target elem is array
	}
	t_cls := descriptor_internal_name(t_elem)
	if t_cls == 'java/lang/Object' {
		return true
	}
	o_cls := descriptor_internal_name(o_elem)
	rc := vm.resolve_class(o_cls)!
	return vm.rc_is_instance(rc, t_cls)
}

// --------------------------------------------------------------------------
// Java exception construction (no user constructors run)
// --------------------------------------------------------------------------

// throw_java creates a Java exception object (detailMessage + stack trace)
// and returns a java_throw error. Construction failures degrade to a plain
// error so implicit-throw paths can never recurse.
pub fn (mut vm Vm) throw_java(mut ts &ThreadState, class_name string, message string) VmError {
	ref := vm.new_exception_object(mut ts, class_name, message) or {
		return VmError{ kind: .java_throw, message: '${class_name}: ${message}', offset: -1 }
	}
	return VmError{ kind: .java_throw, message: message, exception: ref, offset: -1 }
}

// new_exception_object builds a Throwable without running user constructors.
pub fn (mut vm Vm) new_exception_object(mut ts &ThreadState, class_name string, message string) !ObjectRef {
	rc := vm.resolve_class(class_name)!
	ref := vm.alloc_instance(class_name, rc.layout.len)!
	mut o := vm.heap(ref)!
	if slot := rc.field_slot['detailMessage:Ljava/lang/String;'] {
		if message != '' {
			o.slots[slot] = reference_value(vm.intern_units(string_to_units(message))!)
		}
	}
	o.trace = ts.frames.clone()
	return ref
}

// capture_trace snapshots the current Java stack for a Throwable.
pub fn (mut vm Vm) capture_trace(ts &ThreadState) []FrameSnapshot {
	return ts.frames.clone()
}

// --------------------------------------------------------------------------
// Virtual dispatch with lambda/native fallbacks
// --------------------------------------------------------------------------

fn (mut vm Vm) lambda_of(r ObjectRef) ?LambdaData {
	o := vm.heap(r) or { return none }
	if o.kind != .instance {
		return none
	}
	return o.lambda
}

// invoke_virtual_dispatch performs dynamic dispatch on the receiver's class.
// When `e` carries a resolved-CP entry, a monomorphic inline cache short-circuits
// the common pure-bytecode path and is republished on receiver-class changes.
pub fn (mut vm Vm) invoke_virtual_dispatch(recv ObjectRef, cls_name string, e ?&ResolvedCpEntry, name string, desc string, args []JavaValue, mut ts &ThreadState) !JavaValue {
	if entry := e {
		if ic := entry.mic {
			if ic.recv.name == cls_name {
				// cached native target: skip the frame machinery entirely
				// (a native call adds no interpreter frame, so no depth
				// check, locals, or monitor handling applies)
				if ic.target.m.code.len == 0 {
					if nf := ic.target.m.native_fn {
						return vm.call_native_fn(nf, recv, args, mut ts)
					}
				}
				return vm.call_target(ic.target, recv, args, mut ts)
			}
		}
	}
	po := vm.heap(recv)!
	rc := vm.resolve_class_for(po.def_loader, cls_name)!
	mut t := vm.resolve_method(rc, name, desc) or {
		if nf := vm.lookup_native_chain(rc, name, desc) {
			return vm.call_native_fn(nf, recv, args, mut ts)
		}
		if lam := vm.lambda_of(recv) {
			return vm.call_lambda(lam, args, mut ts)
		}
		return err
	}
	if t.m.code.len == 0 {
		// native target — cacheable like bytecode, since the impl is
		// deterministic per (declaring class, name, desc)
		if fn0 := t.m.native_fn {
			if mut entry := e {
				entry.mic = &InlineCache{ recv: rc, target: t }
			}
			return vm.call_native_fn(fn0, recv, args, mut ts)
		}
		if found := vm.lookup_native_chain(t.rc, name, desc) {
			promote_native(t.m, found)
			if mut entry := e {
				entry.mic = &InlineCache{ recv: rc, target: t }
			}
			return vm.call_native_fn(found, recv, args, mut ts)
		}
		if lam := vm.lambda_of(recv) {
			return vm.call_lambda(lam, args, mut ts)
		}
		return vm.call_method_native(t, recv, args, mut ts)
	}
	if mut entry := e {
		// pure bytecode path — publish the inline cache for this site
		entry.mic = &InlineCache{ recv: rc, target: t }
	}
	return vm.call_target(t, recv, args, mut ts)
}

// invoke_interface_or_virtual dispatches invokeinterface: the receiver's
// class chain first (synthetic natives live on concrete classes), then the
// interface hierarchy, then the native/lambda fallbacks.
pub fn (mut vm Vm) invoke_interface_or_virtual(recv ObjectRef, cls_name string, e ?&ResolvedCpEntry, name string, desc string, args []JavaValue, mut ts &ThreadState) !JavaValue {
	if entry := e {
		if ic := entry.mic {
			if ic.recv.name == cls_name {
				return vm.call_target(ic.target, recv, args, mut ts)
			}
		}
	}
	po := vm.heap(recv)!
	rc := vm.resolve_class_for(po.def_loader, cls_name)!
	mut t := vm.resolve_method(rc, name, desc) or {
		// interface default/abstract resolution over the receiver's ifaces
		mut queue := []&RuntimeClass{}
		for ifc in rc.interfaces {
			queue << ifc
		}
		mut ift := ?MethodTarget(none)
		for queue.len > 0 && ift == none {
			ifc := queue[0]
			queue = queue[1..]
			if m := ifc.methods_by_key['${name}:${desc}'] {
				ift = MethodTarget{ rc: ifc, m: m }
			} else {
				for sub in ifc.interfaces {
					queue << sub
				}
			}
		}
		ift or {
			if nf := vm.lookup_native_chain(rc, name, desc) {
				return vm.call_native_fn(nf, recv, args, mut ts)
			}
			if lam := vm.lambda_of(recv) {
				return vm.call_lambda(lam, args, mut ts)
			}
			return err
		}
	}
	if t.m.code.len == 0 {
		if fn0 := t.m.native_fn {
			if mut entry := e {
				entry.mic = &InlineCache{ recv: rc, target: t }
			}
			return vm.call_native_fn(fn0, recv, args, mut ts)
		}
		if found := vm.lookup_native_chain(t.rc, name, desc) {
			promote_native(t.m, found)
			if mut entry := e {
				entry.mic = &InlineCache{ recv: rc, target: t }
			}
			return vm.call_native_fn(found, recv, args, mut ts)
		}
		if lam := vm.lambda_of(recv) {
			return vm.call_lambda(lam, args, mut ts)
		}
		return vm.call_method_native(t, recv, args, mut ts)
	}
	if mut entry := e {
		entry.mic = &InlineCache{ recv: rc, target: t }
	}
	return vm.call_target(t, recv, args, mut ts)
}

// invoke_special_by_name implements invokespecial selection: <init> and
// private methods invoke in the named class; super-calls search the current
// class's superclass chain (ACC_SUPER).
pub fn (mut vm Vm) invoke_special_by_name(current &RuntimeClass, named &RuntimeClass, name string, desc string, receiver ObjectRef, args []JavaValue, mut ts &ThreadState) !JavaValue {
	mut t := MethodTarget{ rc: unsafe { nil }, m: unsafe { nil } }
	mut resolve_err := ?IError(none)
	if named.is_interface {
		t = vm.resolve_interface_method(named, name, desc) or {
			resolve_err = err
			t
		}
	} else {
		t = vm.resolve_method(named, name, desc) or {
			resolve_err = err
			t
		}
	}
	if e := resolve_err {
		// synthesized superclasses and interface default natives carry no
		// MethodInfo entries — fall back to the registry
		if nf := vm.lookup_native_chain(named, name, desc) {
			return vm.call_native_fn(nf, receiver, args, mut ts)
		}
		return e
	}
	if name != '<init>' && t.m.access & acc_private == 0 && current.class.access & acc_super != 0
		&& is_proper_superclass(current, named) {
		if s := current.superc {
			t = vm.resolve_method(s, name, desc)!
		}
	}
	if t.m.code.len == 0 {
		if nf := vm.lookup_native_chain(t.rc, name, desc) {
			return vm.call_native_fn(nf, receiver, args, mut ts)
		}
	}
	return vm.call_target(t, receiver, args, mut ts)
}

fn is_proper_superclass(cur &RuntimeClass, named &RuntimeClass) bool {
	if s := cur.superc {
		if s.name == named.name {
			return true
		}
		return is_proper_superclass(s, named)
	}
	return false
}

// --------------------------------------------------------------------------
// Public API helpers
// --------------------------------------------------------------------------

// normalize_uncaught converts an in-flight java_throw into the public
// .uncaught form for embedders.
pub fn normalize_uncaught(err IError) VmError {
	if err is VmError {
		ve := err as VmError
		if ve.is_java() && ve.kind == .java_throw {
			return VmError{ kind: .uncaught, message: ve.message, exception: ve.exception, offset: -1 }
		}
		return ve
	}
	return VmError{ kind: .runtime, message: err.msg(), offset: -1 }
}
