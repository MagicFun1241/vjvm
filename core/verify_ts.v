module core

// Type-state dataflow verifier (JVMS §4.10.1). Single linear pass over the
// bytecode with declared-frame continuation: at every StackMapTable frame the
// incoming state must be assignable to the declared state, and analysis
// continues with the DECLARED state — no least-common-supertype merges, no
// fixed-point iteration, linear and terminating.
//
// Internal state is slot-based: long/double occupy two slots (value + top
// placeholder); StackMapTable frames are compact (one entry per value) and
// are expanded on load.
//
// dup forms (dup_x1/dup_x2/dup2/dup2_x1/dup2_x2) are checked in their
// category-1 shapes; the category-2 forms are not modeled and reject (javac
// emits them only for exotic patterns — documented limitation).

enum VTag {
	vtop
	vint
	vfloat
	vdouble
	vlong
	vnull
	vuninit_this
	vuninit
	vobj
}

struct VType {
	tag VTag
	cls string
	upc int
}

struct TsState {
mut:
	locals    []VType
	stack     []VType
	reachable bool
}

// ts_assignable reports whether incoming can flow into declared (VM-aware:
// resolves object types through the class hierarchy).
fn (mut vm Vm) ts_assignable(incoming VType, declared VType) bool {
	if declared.tag == .vtop {
		return true // wildcard slot
	}
	if incoming.tag == .vtop {
		return false
	}
	match declared.tag {
		.vint { return incoming.tag == .vint }
		.vfloat { return incoming.tag == .vfloat }
		.vdouble { return incoming.tag == .vdouble }
		.vlong { return incoming.tag == .vlong }
		.vnull { return incoming.tag == .vnull }
		.vuninit_this { return incoming.tag == .vuninit_this || incoming.tag == .vnull }
		.vuninit { return incoming.tag == .vuninit && incoming.upc == declared.upc }
		.vobj {
			if incoming.tag == .vnull || incoming.tag == .vuninit_this {
				return true
			}
			if incoming.tag != .vobj {
				return false
			}
			if incoming.cls == declared.cls {
				return true
			}
			if incoming.cls.starts_with('[') || declared.cls.starts_with('[') {
				return vm.array_assignable(incoming.cls, declared.cls) or { false }
			}
			orc := vm.resolve_class_relaxed(incoming.cls) or { return false }
			return vm.rc_is_instance(orc, declared.cls)
		}
		else { return false }
	}
}

// ts_from_vti converts a parsed verification_type_info to an internal type.
fn ts_from_vti(vt VTypeInfo) VType {
	return match vt.tag {
		0 { VType{ tag: .vtop } }
		1 { VType{ tag: .vint } }
		2 { VType{ tag: .vfloat } }
		3 { VType{ tag: .vdouble } }
		4 { VType{ tag: .vlong } }
		5 { VType{ tag: .vnull } }
		6 { VType{ tag: .vuninit_this } }
		7 { VType{ tag: .vobj, cls: vt.cls } }
		8 { VType{ tag: .vuninit, cls: vt.cls } }
		else { VType{ tag: .vtop } }
	}
}

// ts_expand_frame converts a compact frame entry list to the slot-based form.
fn ts_expand_frame(items []VTypeInfo) []VType {
	mut out := []VType{cap: items.len}
	for vt in items {
		t := ts_from_vti(vt)
		out << t
		if t.tag == .vlong || t.tag == .vdouble {
			out << VType{ tag: .vtop }
		}
	}
	return out
}

// ts_descriptor_type maps a field/descriptor type to verification types
// (boolean/byte/char/short collapse to int per JVMS; cat2 = 2 slots).
fn ts_descriptor_type(desc string) []VType {
	k := field_descriptor_kind(desc) or { return [VType{ tag: .vtop }] }
	match k {
		.int, .boolean, .byte, .char, .short { return [VType{ tag: .vint }] }
		.long { return [VType{ tag: .vlong }, VType{ tag: .vtop }] }
		.float { return [VType{ tag: .vfloat }] }
		.double { return [VType{ tag: .vdouble }, VType{ tag: .vtop }] }
		.reference { return [VType{ tag: .vobj, cls: descriptor_internal_name(desc) }] }
		else { return [VType{ tag: .vtop }] }
	}
}

fn ts_int() VType { return VType{ tag: .vint } }

// ts_push appends a value (plus a category-2 top placeholder when needed).
fn ts_push(mut st TsState, v VType) {
	st.stack << v
	if v.tag == .vlong || v.tag == .vdouble {
		st.stack << VType{ tag: .vtop }
	}
}

fn vtype_str(v VType) string {
	return match v.tag {
		.vtop { 'top' }
		.vint { 'int' }
		.vfloat { 'float' }
		.vdouble { 'double' }
		.vlong { 'long' }
		.vnull { 'null' }
		.vuninit_this { 'uninitializedThis' }
		.vuninit { 'uninitialized(${v.upc})' }
		.vobj { v.cls }
	}
}

// ts_pop checks the top slot assignable to want and pops (plus placeholder
// for category-2).
fn ts_pop(mut st TsState, want VType, ctx string, pc int) !VType {
	$if debug_ts2 ? {
		eprintln('pop want=${vtype_str(want)} depth=${st.stack.len}')
	}
	if want.tag == .vlong || want.tag == .vdouble {
		// category-2: value sits below the top placeholder
		if st.stack.len < 2 {
			return VmError{ kind: .verification, message: '${ctx}@${pc}: operand stack underflow', offset: pc }
		}
		val := st.stack[st.stack.len - 2]
		ph := st.stack[st.stack.len - 1]
		if ph.tag != .vtop {
			return VmError{ kind: .verification, message: '${ctx}@${pc}: missing category-2 placeholder', offset: pc }
		}
		if !vm_ts_shape_assignable(val, want) {
			return VmError{
				kind:    .verification
				message: '${ctx}@${pc}: stack top ${vtype_str(val)} is not assignable to ${vtype_str(want)}'
				offset:  pc
			}
		}
		st.stack.delete(st.stack.len - 1)
		st.stack.delete(st.stack.len - 1)
		return val
	}
	if st.stack.len == 0 {
		return VmError{ kind: .verification, message: '${ctx}@${pc}: operand stack underflow', offset: pc }
	}
	top := st.stack[st.stack.len - 1]
	if !vm_ts_shape_assignable(top, want) {
		return VmError{
			kind:    .verification
			message: '${ctx}@${pc}: stack top ${vtype_str(top)} is not assignable to ${vtype_str(want)}'
			offset:  pc
		}
	}
	st.stack.delete(st.stack.len - 1)
	return top
}

// vm_ts_shape_assignable is the shape-only assignability for pops; reference
// type checking (hierarchy) happens through vm.ts_assignable at call sites
// that have the receiver. Null passes any reference; obj matches obj.
fn vm_ts_shape_assignable(incoming VType, want VType) bool {
	if want.tag == .vtop {
		return true
	}
	match want.tag {
		.vobj {
			if incoming.tag == .vobj || incoming.tag == .vnull {
				return true // hierarchy checked separately where needed
			}
			return incoming.tag == .vuninit_this || incoming.tag == .vuninit
		}
		else {
			return incoming.tag == want.tag
		}
	}
}

// ts_pop_args pops arguments right-to-left checking each declared kind.
fn ts_pop_args(mut st TsState, kinds []ValueKind, ctx string, pc int) ! {
	// args are popped right-to-left; ts_pop is cat2-aware so one call per arg
	for i := kinds.len - 1; i >= 0; i-- {
		types := ts_descriptor_type(kind_desc(kinds[i]))
		ts_pop(mut st, types[0], ctx, pc)!
	}
}

// ts_locals_check verifies locals[n] is assignable to want.
fn (mut vm Vm) ts_locals_check(st TsState, n int, want VType, ctx string, pc int) ! {
	if n < 0 || n >= st.locals.len {
		return VmError{ kind: .verification, message: '${ctx}@${pc}: local ${n} out of range (${st.locals.len} locals)', offset: pc }
	}
	if !vm.ts_assignable(st.locals[n], want) {
		return VmError{
			kind:    .verification
			message: '${ctx}@${pc}: local ${n} ${vtype_str(st.locals[n])} is not ${vtype_str(want)}'
			offset:  pc
		}
	}
}

// ts_locals_check_store verifies a store can happen (index valid; a cat2
// store needs room) then writes.
fn ts_locals_check_store(mut st TsState, n int, v VType, ctx string, pc int) ! {
	need := if v.tag == .vlong || v.tag == .vdouble { 2 } else { 1 }
	if n < 0 || n + need > st.locals.len {
		return VmError{ kind: .verification, message: '${ctx}@${pc}: local ${n} out of range (${st.locals.len} locals)', offset: pc }
	}
	st.locals[n] = v
	if need == 2 {
		st.locals[n + 1] = VType{ tag: .vtop }
	}
}

// ts_check_incoming verifies the state flowing into a declared frame.
fn (mut vm Vm) ts_check_incoming(rc_name string, m_name string, incoming TsState, declared TsState, pc int) ! {
	if declared.locals.len > incoming.locals.len {
		return VmError{
			kind:    .verification
			message: '${rc_name}.${m_name}@${pc}: incoming locals ${incoming.locals.len} < declared ${declared.locals.len}'
			offset:  pc
		}
	}
	// extra incoming locals beyond the declared count are dead (chop frames)
	for i in 0 .. declared.locals.len {
		if !vm.ts_assignable(incoming.locals[i], declared.locals[i]) {
			return VmError{
				kind:    .verification
				message: '${rc_name}.${m_name}@${pc}: local ${i} ${vtype_str(incoming.locals[i])} not assignable to ${vtype_str(declared.locals[i])}'
				offset:  pc
			}
		}
	}
	if incoming.stack.len != declared.stack.len {
		return VmError{
			kind:    .verification
			message: '${rc_name}.${m_name}@${pc}: incoming stack depth ${incoming.stack.len} != declared ${declared.stack.len}'
			offset:  pc
		}
	}
	for i in 0 .. declared.stack.len {
		if !vm.ts_assignable(incoming.stack[i], declared.stack[i]) {
			return VmError{
				kind:    .verification
				message: '${rc_name}.${m_name}@${pc}: stack ${i} ${vtype_str(incoming.stack[i])} not assignable to ${vtype_str(declared.stack[i])}'
				offset:  pc
			}
		}
	}
}

// ts_uninit_replace replaces every occurrence of old with new in locals+stack
// (invokespecial <init> completing construction).
fn ts_uninit_replace(mut st TsState, old VType, new VType) {
	for i in 0 .. st.locals.len {
		if st.locals[i] == old {
			st.locals[i] = new
		}
	}
	for i in 0 .. st.stack.len {
		if st.stack[i] == old {
			st.stack[i] = new
		}
	}
}

// ts_check_branch verifies the post-instruction state against the declared
// frame of a branch target.
fn (mut vm Vm) ts_check_branch(rc &RuntimeClass, m &MethodInfo, declared map[int]TsState, target int, st TsState, at int) ! {
	df := declared[target] or {
		return VmError{ kind: .verification, message: '${rc.name}.${m.name}@${at}: branch target ${target} has no stack map frame', offset: at }
	}
	vm.ts_check_incoming(rc.name, m.name, st, df, target)!
}

// vm_verify_method_typestate runs the type-state dataflow pass for one
// method with declared StackMapTable frames.
pub fn (mut vm Vm) vm_verify_method_typestate(rc &RuntimeClass, m &MethodInfo) ! {
	mut declared := map[int]TsState{}
	for fr in m.smframes {
		declared[fr.offset] = TsState{ locals: ts_expand_frame(fr.locals), stack: ts_expand_frame(fr.stack), reachable: true }
	}
	for h in m.handlers {
		if h.handler_pc !in declared {
			return VmError{ kind: .verification, message: '${rc.name}.${m.name}: exception handler at ${h.handler_pc} has no stack map frame', offset: -1 }
		}
	}
	// initial state
	mut cur := TsState{ reachable: true }
	if m.access & acc_static == 0 {
		if m.name == '<init>' {
			cur.locals << VType{ tag: .vuninit_this }
		} else {
			cur.locals << VType{ tag: .vobj, cls: rc.name }
		}
	}
	for adesc in m.desc.args {
		for t in ts_descriptor_type(adesc) {
			cur.locals << t
		}
	}
	// pad to max_locals: stores may initialize higher slots
	for cur.locals.len < m.max_locals {
		cur.locals << VType{ tag: .vtop }
	}
	mut pc := 0
	for pc < m.code.len {
		if pc in declared {
			if cur.reachable {
				// exception-handler entries are reached via athrow edges
				// (checked in the athrow transition); implicit fault edges
				// are documented-unchecked
				vm.ts_check_incoming(rc.name, m.name, cur, declared[pc], pc)!
			}
			// adopt the declared state, padded to max_locals — declared
			// frames reference arg-count locals but slots up to max_locals
			// are writable (top-filled)
			mut locals := declared[pc].locals.clone()
			for locals.len < m.max_locals {
				locals << VType{ tag: .vtop }
			}
			cur = TsState{ locals: locals, stack: declared[pc].stack.clone(), reachable: true }
		} else if !cur.reachable {
			// unreachable instruction outside any frame — skip
			pc++
			continue
		}
		// jump targets from this instruction
		mut targets := []int{}
		mut flows := true
		op := m.code[pc]
		match op {
			0x99...0x9e, 0x9f...0xa4, 0xa5, 0xa6, 0xc6, 0xc7 {
				off := int(i16(u16(m.code[pc + 1]) << 8 | u16(m.code[pc + 2])))
				targets << pc + off
			}
			0xa7 { // goto — no fall-through
				off := int(i16(u16(m.code[pc + 1]) << 8 | u16(m.code[pc + 2])))
				targets << pc + off
				flows = false
			}
			0xc8 { // goto_w
				off := int(i32(u32(m.code[pc + 1]) << 24 | u32(m.code[pc + 2]) << 16 | u32(m.code[pc + 3]) << 8 | u32(m.code[pc + 4])))
				targets << pc + off
				flows = false
			}
			0xaa { // tableswitch
				mut p := pc + 1
				p += (4 - (p % 4)) % 4
				rd := fn (b []u8, i int) int {
					return int(i32(u32(b[i]) << 24 | u32(b[i + 1]) << 16 | u32(b[i + 2]) << 8 | u32(b[i + 3])))
				}
				targets << pc + rd(m.code, p)
				low := rd(m.code, p + 4)
				high := rd(m.code, p + 8)
				for k := 0; k <= high - low; k++ {
					targets << pc + rd(m.code, p + 12 + k * 4)
				}
				flows = false
			}
			0xab { // lookupswitch
				mut p := pc + 1
				p += (4 - (p % 4)) % 4
				rd := fn (b []u8, i int) int {
					return int(i32(u32(b[i]) << 24 | u32(b[i + 1]) << 16 | u32(b[i + 2]) << 8 | u32(b[i + 3])))
				}
				targets << pc + rd(m.code, p)
				npairs := rd(m.code, p + 4)
				for k := 0; k < npairs; k++ {
					targets << pc + rd(m.code, p + 8 + k * 8 + 4)
				}
				flows = false
			}
			0xac...0xb1, 0xbf { // returns, athrow — no fall-through
				flows = false
			}
			else {}
		}
		$if debug_ts ? {
			eprintln('ts@${pc} op=0x${m.code[pc]:02x} stack=${cur.stack.len} locals=${cur.locals.len}')
		}
		vm.ts_step(mut cur, rc, m, pc)!
		$if debug_ts ? {
			mut ds := ''
			for v in cur.stack {
				ds += ' ' + vtype_str(v)
			}
			mut ls := ''
			for v in cur.locals {
				ls += ' ' + vtype_str(v)
			}
			eprintln('  after: stack=${cur.stack.len} [${ds}] locals=[${ls}]')
			if cur.locals.len > 4 && cur.locals[4].cls == 'java/lang/Object' && rc.name.contains('Coll') {
				eprintln('  ^^ local 4 became Object at pc ${pc}')
			}
		}
		if !flows {
			cur.reachable = false
		}
		for t in targets {
			vm.ts_check_branch(rc, m, declared, t, cur, pc)!
		}
		if cur.stack.len > m.max_stack {
			return VmError{ kind: .verification, message: '${rc.name}.${m.name}@${pc}: operand stack ${cur.stack.len} exceeds max_stack ${m.max_stack}', offset: pc }
		}
		if cur.locals.len > m.max_locals {
			return VmError{ kind: .verification, message: '${rc.name}.${m.name}@${pc}: locals ${cur.locals.len} exceed max_locals ${m.max_locals}', offset: pc }
		}
		// advance past operands (same rules as the structural pass)
		mut adv := 1
		op_len := opcode_operand_len(op)
		match op_len {
			-1 {
				if op == 0xaa {
					mut p := pc + 1
					p += (4 - (p % 4)) % 4
					low := int(i32(u32(m.code[p + 4]) << 24 | u32(m.code[p + 5]) << 16 | u32(m.code[p + 6]) << 8 | u32(m.code[p + 7])))
					high := int(i32(u32(m.code[p + 8]) << 24 | u32(m.code[p + 9]) << 16 | u32(m.code[p + 10]) << 8 | u32(m.code[p + 11])))
					adv = p + 12 + (high - low + 1) * 4 - pc
				} else {
					mut p := pc + 1
					p += (4 - (p % 4)) % 4
					npairs := int(i32(u32(m.code[p + 4]) << 24 | u32(m.code[p + 5]) << 16 | u32(m.code[p + 6]) << 8 | u32(m.code[p + 7])))
					adv = p + 8 + npairs * 8 - pc
				}
			}
			-2 {
				wop := m.code[pc + 1]
				adv = if wop == 0x84 { 6 } else { 4 }
			}
			else {
				adv = 1 + op_len
			}
		}
		pc += adv
	}
}
