module core

import math

// Class-file parser (JVMS ch4, Java 17 = major 61). Constant-pool entries are
// resolved eagerly where they only reference earlier entries (utf8/class/nat
// text), so later resolution work only needs the VM for classes and strings.

pub const acc_public = 0x0001
pub const acc_private = 0x0002
pub const acc_protected = 0x0004
pub const acc_static = 0x0008
pub const acc_final = 0x0010
pub const acc_super = 0x0020
pub const acc_synchronized = 0x0020
pub const acc_volatile = 0x0040
pub const acc_bridge = 0x0040
pub const acc_varargs = 0x0080
pub const acc_native = 0x0100
pub const acc_interface = 0x0200
pub const acc_abstract = 0x0400
pub const acc_strict = 0x0800
pub const acc_synthetic = 0x1000
pub const acc_enum = 0x4000

pub enum CpKind {
	empty
	utf8
	integer
	float
	long
	double
	class
	string
	field
	method
	interface_method
	name_type
	method_handle
	method_type
	dynamic
	invoke_dynamic
	module
	package
}

pub struct Constant {
pub mut:
	kind  CpKind
	a     u32    // raw first operand: index, bootstrap index, handle kind, value
	b     u32    // raw second operand: index
	s     string // utf8 text / class name / nat name / resolved descriptor carrier
	desc  string // nat descriptor / methodtype descriptor / ref descriptor
	cls   string // resolved class for field/method refs and method handles
	units []u16  // exact UTF-16 content of utf8 entries
	i     i64
	f     f64
}

pub struct FieldInfo {
pub mut:
	access      u16
	name        string
	descriptor  string
	kind        ValueKind
	annotations []AnnotationData
	has_const   bool
	const_cp    u16
}

pub struct ExceptionHandler {
pub mut:
	start_pc   int
	end_pc     int
	handler_pc int
	catch_type string // '' = catch-all (catch_type index 0)
}

pub struct LineEntry {
pub mut:
	pc   int
	line int
}

// VTypeInfo is one verification_type_info entry (JVMS 4.7.4):
// tags 0 top, 1 int, 2 float, 3 double, 4 long, 5 null, 6 uninit_this,
// 7 object (cls = resolved class name), 8 uninit (cls = 'pc:<offset>').
pub struct VTypeInfo {
pub mut:
	tag u8
	cls string
}

// StackMapFrame is a decoded StackMapTable frame; offset is absolute
// bytecode offset.
pub struct StackMapFrame {
pub mut:
	offset int
	locals []VTypeInfo
	stack  []VTypeInfo
}

pub struct MethodInfo {
pub mut:
	access       u16
	name         string
	descriptor   string
	desc         MethodDesc
	annotations  []AnnotationData
	anno_default ?&AnnValue
	native_fn    ?NativeFn // direct native impl, filled for JDK methods
	code         []u8
	max_stack    int
	max_locals   int
	handlers     []ExceptionHandler
	lines        []LineEntry
	throws       []string
	smframes     []StackMapFrame
}

pub struct BootstrapMethod {
pub mut:
	handle u16
	args   []u16
}

pub struct RecordComponent {
pub mut:
	name       string
	descriptor string
}

pub struct JavaClass {
pub mut:
	name              string
	super_name        string
	access            u16
	constants         []Constant
	fields            []FieldInfo
	methods           []MethodInfo
	interfaces        []string
	annotations       []AnnotationData
	major             u16
	nest_host         string
	permitted         []string
	record_components []RecordComponent
	bootstraps        []BootstrapMethod
	signature         string
	source_file       string
	synthetic         bool
	defining_loader u64
}

// find_field locates a declared field by name+descriptor.
pub fn (c &JavaClass) find_field(name string, desc string) ?FieldInfo {
	for f in c.fields {
		if f.name == name && f.descriptor == desc {
			return f
		}
	}
	return none
}

// find_method locates a declared method by name+descriptor.
pub fn (c &JavaClass) find_method(name string, desc string) ?MethodInfo {
	for m in c.methods {
		if m.name == name && m.descriptor == desc {
			return m
		}
	}
	return none
}

fn cp_utf8(c []Constant, index u16) !Constant {
	if int(index) >= c.len {
		return VmError{ kind: .format, message: 'constant ${index} out of range (len ${c.len})', offset: -1 }
	}
	if c[index].kind != .utf8 {
		return VmError{ kind: .format, message: 'constant ${index} is not Utf8 (kind ${c[index].kind})', offset: -1 }
	}
	return c[index]
}

fn cp_class(c []Constant, index u16) !string {
	if int(index) >= c.len || c[index].kind != .class {
		kind := if int(index) < c.len { c[index].kind.str() } else { 'oob' }
		eprint('DBG cp_class fail ${index} kind=${kind}
')
		return VmError{ kind: .format, message: 'constant ${index} is not Class', offset: -1 }
	}
	return c[index].s
}

// ---------------------------------------------------------------------------
// Byte reader
// ---------------------------------------------------------------------------

struct Reader {
	data []u8
mut:
	pos int
}

fn (mut r Reader) u1() !u8 {
	if r.pos >= r.data.len {
		return VmError{ kind: .format, message: 'unexpected end of class file', offset: -1 }
	}
	v := r.data[r.pos]
	r.pos++
	return v
}

fn (mut r Reader) u2() !u16 {
	a := r.u1()!
	b := r.u1()!
	return (u16(a) << 8) | u16(b)
}

fn (mut r Reader) u4() !u32 {
	a := r.u2()!
	b := r.u2()!
	return (u32(a) << 16) | u32(b)
}

fn (mut r Reader) i4() !i64 {
	v := i64(r.u4()!)
	return i64(i32(v))
}

fn (mut r Reader) bytes(n int) ![]u8 {
	if n < 0 || r.pos + n > r.data.len {
		return VmError{ kind: .format, message: 'unexpected end of class file', offset: -1 }
	}
	out := r.data[r.pos..r.pos + n].clone()
	r.pos += n
	return out
}

fn (mut r Reader) skip(n int) ! {
	_ = r.bytes(n)!
}

// ---------------------------------------------------------------------------
// Parser
// ---------------------------------------------------------------------------

pub fn parse_class(data []u8) !JavaClass {
	mut r := Reader{ data: data }
	if r.u4()! != 0xcafebabe {
		return VmError{ kind: .format, message: 'bad class-file magic', offset: -1 }
	}
	_ = r.u2()! // minor
	major := r.u2()!
	if major > 61 {
		return VmError{ kind: .unsupported, message: 'class-file version ${major} is newer than Java 17', offset: -1 }
	}
	if major < 45 {
		return VmError{ kind: .format, message: 'class-file version ${major} is too old', offset: -1 }
	}
	cp_count := int(r.u2()!)
	mut cp := []Constant{len: cp_count}
	mut i := 1
	for i < cp_count {
		tag := r.u1()!
		mut c := Constant{}
		mut wide := false
		match tag {
			1 {
				n := int(r.u2()!)
				raw := r.bytes(n)!
				units := mutf8_decode(raw)
				c = Constant{ kind: .utf8, s: units_to_string(units), units: units }
			}
			3 { c = Constant{ kind: .integer, i: r.i4()! } }
			4 { c = Constant{ kind: .float, f: f64(math.f32_from_bits(r.u4()!)) } }
			5 {
				hi := r.u4()!
				lo := r.u4()!
				wide = true
				c = Constant{ kind: .long, i: (i64(hi) << 32) | i64(lo) }
			}
			6 {
				hi := r.u4()!
				lo := r.u4()!
				wide = true
				c = Constant{ kind: .double, f: math.f64_from_bits((u64(hi) << 32) | u64(lo)) }
			}
			7 {
				idx := r.u2()!
				c = Constant{ kind: .class, a: u32(idx) }
				if name := try_cp_class(cp, idx) {
					c.s = name
				}
			}
			8 {
				idx := r.u2()!
				c = Constant{ kind: .string, a: u32(idx) }
				if int(idx) < cp.len && cp[idx].kind == .utf8 {
					c.s = cp[idx].s
					c.units = cp[idx].units
				}
			}
			9, 10, 11 {
				cls_idx := r.u2()!
				nat_idx := r.u2()!
				kind := match tag {
					9 { CpKind.field }
					10 { CpKind.method }
					else { CpKind.interface_method }
				}
				c = Constant{ kind: kind, a: u32(cls_idx), b: u32(nat_idx) }
				if cls_name := try_cp_class(cp, cls_idx) {
					c.cls = cls_name
				}
				if nat := try_cp_nat(cp, nat_idx) {
					c.s = nat.s
					c.desc = nat.desc
				}
			}
			12 {
				n1 := r.u2()!
				n2 := r.u2()!
				c = Constant{ kind: .name_type, a: u32(n1), b: u32(n2) }
				if int(n1) < cp.len && cp[n1].kind == .utf8 {
					c.s = cp[n1].s
				}
				if int(n2) < cp.len && cp[n2].kind == .utf8 {
					c.desc = cp[n2].s
				}
			}
			15 {
				kind := u32(r.u1()!)
				ref := r.u2()!
				c = Constant{ kind: .method_handle, a: kind, b: u32(ref) }
				if int(ref) < cp.len && cp[ref].kind in [.field, .method, .interface_method] {
					e := cp[ref]
					c.cls = e.cls
					c.s = e.s
					c.desc = e.desc
				}
			}
			16 {
				idx := r.u2()!
				c = Constant{ kind: .method_type, a: u32(idx) }
				if int(idx) < cp.len && cp[idx].kind == .utf8 {
					c.desc = cp[idx].s
				}
			}
			17, 18 {
				bsm := r.u2()!
				nat_idx := r.u2()!
				kind := if tag == 17 { CpKind.dynamic } else { CpKind.invoke_dynamic }
				c = Constant{ kind: kind, a: u32(bsm), b: u32(nat_idx) }
				if nat := try_cp_nat(cp, nat_idx) {
					c.s = nat.s
					c.desc = nat.desc
				}
			}
			19, 20 {
				idx := r.u2()!
				c = Constant{ kind: if tag == 19 { CpKind.module } else { CpKind.package }, a: u32(idx) }
				if name := try_cp_class(cp, idx) {
					c.s = name
				}
			}
			else {
				return VmError{ kind: .format, message: 'unknown constant-pool tag ${tag}', offset: -1 }
			}
		}
		cp[i] = c
		i += if wide { 2 } else { 1 }
	}
	resolve_deferred_cp(mut cp)
	return parse_class_body(mut r, cp, major)
}

// try_cp_class returns none when the target is not yet parsed (forward ref).
fn try_cp_class(cp []Constant, idx u16) ?string {
	if int(idx) >= cp.len || cp[idx].kind != .class {
		return none
	}
	return cp[idx].s
}

fn try_cp_nat(cp []Constant, idx u16) ?Constant {
	if int(idx) >= cp.len || cp[idx].kind != .name_type {
		return none
	}
	return cp[idx]
}

// resolve_deferred_cp fills constants that referenced entries parsed after
// them (javac emits forward references to Class/NameAndType routinely).
// Runs to a fixpoint because MethodHandle -> Methodref -> Class chains are
// filled in dependency order.
fn resolve_deferred_cp(mut cp []Constant) {
	for pass := 0; pass < 8; pass++ {
		deferred_cp_pass(mut cp)
	}
}

fn deferred_cp_pass(mut cp []Constant) {
	for k := 1; k < cp.len; k++ {
		if cp[k].kind == .empty {
			continue
		}
		kind := cp[k].kind
		a := cp[k].a
		b := cp[k].b
		match kind {
			.class {
				if cp[k].s.len == 0 && a > 0 && int(a) < cp.len && cp[a].s.len > 0 {
					cp[k].s = cp[a].s
				}
			}
			.string {
				if cp[k].units.len == 0 && a > 0 && int(a) < cp.len && cp[a].s.len > 0 {
					cp[k].s = cp[a].s
					cp[k].units = cp[a].units
				}
			}
			.name_type {
				if cp[k].s.len == 0 && a > 0 && int(a) < cp.len && cp[a].s.len > 0 {
					cp[k].s = cp[a].s
				}
				if cp[k].desc.len == 0 && b > 0 && int(b) < cp.len && cp[b].s.len > 0 {
					cp[k].desc = cp[b].s
				}
			}
			.field, .method, .interface_method {
				if cp[k].cls.len == 0 && a > 0 && int(a) < cp.len && cp[a].s.len > 0 {
					cp[k].cls = cp[a].s
				}
				if cp[k].s.len == 0 && b > 0 && int(b) < cp.len && cp[b].s.len > 0 {
					cp[k].s = cp[b].s
				}
				if cp[k].desc.len == 0 && b > 0 && int(b) < cp.len && cp[b].desc.len > 0 {
					cp[k].desc = cp[b].desc
				}
			}
			.method_handle {
				if int(b) > 0 && int(b) < cp.len {
					if cp[k].cls.len == 0 && cp[b].cls.len > 0 {
						cp[k].cls = cp[b].cls
					}
					if cp[k].s.len == 0 && cp[b].s.len > 0 {
						cp[k].s = cp[b].s
					}
					if cp[k].desc.len == 0 && cp[b].desc.len > 0 {
						cp[k].desc = cp[b].desc
					}
				}
			}
			.method_type {
				if cp[k].desc.len == 0 && a > 0 && int(a) < cp.len && cp[a].s.len > 0 {
					cp[k].desc = cp[a].s
				}
			}
			.dynamic, .invoke_dynamic {
				if cp[k].s.len == 0 && b > 0 && int(b) < cp.len && cp[b].s.len > 0 {
					cp[k].s = cp[b].s
				}
				if cp[k].desc.len == 0 && b > 0 && int(b) < cp.len && cp[b].desc.len > 0 {
					cp[k].desc = cp[b].desc
				}
			}
			.module, .package {
				if cp[k].s.len == 0 && int(a) < cp.len && cp[a].s.len > 0 {
					cp[k].s = cp[a].s
				}
			}
			else {}
		}
	}
}

fn parse_class_body(mut r Reader, cp []Constant, major u16) !JavaClass {
	_ = major
	access := r.u2()!
	this_class := r.u2()!
	super_class := r.u2()!
	class_name := cp_class(cp, this_class)!
	super_name := if super_class == 0 { '' } else { cp_class(cp, super_class)! }
	interfaces_count := int(r.u2()!)
	mut interfaces := []string{}
	for _ in 0 .. interfaces_count {
		interfaces << cp_class(cp, r.u2()!)!
	}
	// fields
	mut fields := []FieldInfo{}
	for _ in 0 .. int(r.u2()!) {
		facc := r.u2()!
		fname := (cp_utf8(cp, r.u2()!)!).s
		fdesc := (cp_utf8(cp, r.u2()!)!).s
		kind := field_descriptor_kind(fdesc)!
		mut has_const := false
		mut const_cp := u16(0)
		mut fanns := []AnnotationData{}
		for _ in 0 .. int(r.u2()!) {
			an := (cp_utf8(cp, r.u2()!)!).s
			n := int(r.u4()!)
			if an == 'ConstantValue' && n == 2 {
				has_const = true
				const_cp = r.u2()!
			} else if an == 'RuntimeVisibleAnnotations' {
				fanns = parse_annotations(r.bytes(n)!, cp)!
			} else {
				r.skip(n)!
			}
		}
		fields << FieldInfo{ access: facc, name: fname, descriptor: fdesc, kind: kind, annotations: fanns, has_const: has_const, const_cp: const_cp }
	}
	// methods
	mut methods := []MethodInfo{}
	for _ in 0 .. int(r.u2()!) {
		macc := r.u2()!
		mname := (cp_utf8(cp, r.u2()!)!).s
		mdesc := (cp_utf8(cp, r.u2()!)!).s
		desc := parse_method_descriptor(mdesc)!
		mut m := MethodInfo{ access: macc, name: mname, descriptor: mdesc, desc: desc }
		for _ in 0 .. int(r.u2()!) {
			an := (cp_utf8(cp, r.u2()!)!).s
			n := int(r.u4()!)
			body := r.bytes(n)!
			if an == 'Code' {
				// initial locals for StackMapTable chaining: receiver (for
				// instance methods) + descriptor args, compact form
				mut initial_locals := []VTypeInfo{}
				if macc & acc_static == 0 {
					if mname == '<init>' {
						initial_locals << VTypeInfo{ tag: 6 }
					} else {
						initial_locals << VTypeInfo{ tag: 7, cls: class_name }
					}
				}
				for ai, kd in desc.arg_kinds {
					initial_locals << vti_from_kind(kd, descriptor_internal_name(desc.args[ai]))
				}
				ci := parse_code(body, cp, initial_locals)!
				m.max_stack = ci.max_stack
				m.max_locals = ci.max_locals
				m.code = ci.code
				m.handlers = ci.handlers
				m.lines = ci.lines
				m.smframes = ci.smframes
			} else if an == 'Exceptions' {
				mut q := Reader{ data: body }
				for _ in 0 .. int(q.u2()!) {
					m.throws << cp_class(cp, q.u2()!)!
				}
			} else if an == 'RuntimeVisibleAnnotations' {
				m.annotations = parse_annotations(body, cp)!
			} else if an == 'AnnotationDefault' {
				m.anno_default = parse_annotation_default(body, cp)!
			}
		}
		methods << m
	}
	// class attributes
	mut jc := JavaClass{ name: class_name, super_name: super_name, access: access, constants: cp, fields: fields, methods: methods, interfaces: interfaces, major: major }
	if access & acc_synthetic != 0 {
		jc.synthetic = true
	}
	for _ in 0 .. int(r.u2()!) {
		an := (cp_utf8(cp, r.u2()!)!).s
		n := int(r.u4()!)
		body := r.bytes(n)!
		match an {
			'SourceFile' {
				mut q := Reader{ data: body }
				jc.source_file = (cp_utf8(cp, q.u2()!)!).s
			}
			'RuntimeVisibleAnnotations' {
				jc.annotations = parse_annotations(body, cp)!
			}
			'Signature' {
				mut q := Reader{ data: body }
				jc.signature = (cp_utf8(cp, q.u2()!)!).s
			}
			'NestHost' {
				mut q := Reader{ data: body }
				jc.nest_host = cp_class(cp, q.u2()!)!
			}
			'NestMembers' {
				mut q := Reader{ data: body }
				for _ in 0 .. int(q.u2()!) {
					_ = cp_class(cp, q.u2()!)!
				}
			}
			'PermittedSubclasses' {
				mut q := Reader{ data: body }
				for _ in 0 .. int(q.u2()!) {
					jc.permitted << cp_class(cp, q.u2()!)!
				}
			}
			'BootstrapMethods' {
				mut q := Reader{ data: body }
				for _ in 0 .. int(q.u2()!) {
					handle := q.u2()!
					mut args := []u16{}
					for _ in 0 .. int(q.u2()!) {
						args << q.u2()!
					}
					jc.bootstraps << BootstrapMethod{ handle: handle, args: args }
				}
			}
			'Record' {
				// Record_attribute { u2 components_count; components[] }
				// RecordComponent { u2 name; u2 desc; u2 attrs_count; attrs[] }
				mut q := Reader{ data: body }
				for _ in 0 .. int(q.u2()!) {
					cname := (cp_utf8(cp, q.u2()!)!).s
					cdesc := (cp_utf8(cp, q.u2()!)!).s
					for _ in 0 .. int(q.u2()!) {
						_ = q.u2()! // attribute name index
						q.skip(int(q.u4()!))!
					}
					jc.record_components << RecordComponent{ name: cname, descriptor: cdesc }
				}
			}
			'Synthetic' {
				jc.synthetic = true
			}
			else {}
		}
	}
	return jc
}

struct CodeInfo {
mut:
	max_stack  int
	max_locals int
	code       []u8
	handlers   []ExceptionHandler
	lines      []LineEntry
	smframes   []StackMapFrame
}

// parse_vtype decodes one verification_type_info entry (9 forms).
fn parse_vtype(mut q Reader, cp []Constant) !VTypeInfo {
	tag := q.u1()!
	mut vt := VTypeInfo{ tag: tag }
	match tag {
		7 {
			// object: cpool index of a Class entry
			vt.cls = cp_class(cp, q.u2()!)!
		}
		8 {
			// uninitialized(new_object): store the new-opcode offset
			vt.cls = 'pc:${q.u2()!}'
		}
		0, 1, 2, 3, 4, 5, 6 {}
		else {
			return VmError{ kind: .format, message: 'bad verification_type_info tag ${tag}', offset: -1 }
		}
	}
	return vt
}

// parse_stackmap decodes the StackMapTable attribute body into absolute-offset
// frames. Offset chaining: the first frame's offset IS its offset_delta;
// later frames add delta+1 (JVMS 4.7.4).
// vti_from_kind maps a descriptor kind to a verification_type_info entry
// (compact: long/double are one entry).
fn vti_from_kind(k ValueKind, cls string) VTypeInfo {
	return match k {
		.int, .boolean, .byte, .char, .short { VTypeInfo{ tag: 1 } }
		.long { VTypeInfo{ tag: 4 } }
		.float { VTypeInfo{ tag: 2 } }
		.double { VTypeInfo{ tag: 3 } }
		.reference { VTypeInfo{ tag: 7, cls: cls } }
		else { VTypeInfo{ tag: 0 } }
	}
}

fn parse_stackmap(body []u8, cp []Constant, initial_locals []VTypeInfo) ![]StackMapFrame {
	mut q := Reader{ data: body }
	count := int(q.u2()!)
	mut frames := []StackMapFrame{cap: count}
	mut prev_offset := -1
	mut running_locals := initial_locals.clone()
	// frame offset: the first frame's offset IS its delta; later frames are
	// previous + delta + 1 (JVMS 4.7.4)
	next_offset := fn (prev int, delta int) int {
		return if prev < 0 { delta } else { prev + delta + 1 }
	}
	for _ in 0 .. count {
		ftype := q.u1()!
		mut fr := StackMapFrame{}
		if ftype < 64 {
			// same_frame: locals unchanged
			fr.offset = next_offset(prev_offset, int(ftype))
			fr.locals = running_locals.clone()
		} else if ftype < 128 {
			// same_locals_1_stack_item: one stack item, locals unchanged
			fr.offset = next_offset(prev_offset, int(ftype) - 64)
			fr.locals = running_locals.clone()
			fr.stack << parse_vtype(mut q, cp)!
		} else if ftype >= 248 && ftype <= 250 {
			// chop_frame k = 251 - type: remove k trailing locals
			k := 251 - int(ftype)
			fr.offset = next_offset(prev_offset, int(q.u2()!))
			if k > running_locals.len {
				return VmError{ kind: .format, message: 'chop_frame removes ${k} of ${running_locals.len} locals', offset: -1 }
			}
			running_locals = running_locals[..running_locals.len - k].clone()
			fr.locals = running_locals.clone()
		} else if ftype == 251 {
			// same_frame_extended: locals unchanged
			fr.offset = next_offset(prev_offset, int(q.u2()!))
			fr.locals = running_locals.clone()
		} else if ftype < 255 {
			// append_frame k = type - 251: add k trailing locals
			k := int(ftype) - 251
			fr.offset = next_offset(prev_offset, int(q.u2()!))
			for _ in 0 .. k {
				running_locals << parse_vtype(mut q, cp)!
			}
			fr.locals = running_locals.clone()
		} else {
			// full_frame: locals REPLACED with the declared list
			fr.offset = next_offset(prev_offset, int(q.u2()!))
			nlocals := int(q.u2()!)
			running_locals = []VTypeInfo{cap: nlocals}
			for _ in 0 .. nlocals {
				running_locals << parse_vtype(mut q, cp)!
			}
			fr.locals = running_locals.clone()
			nstack := int(q.u2()!)
			for _ in 0 .. nstack {
				fr.stack << parse_vtype(mut q, cp)!
			}
		}
		prev_offset = fr.offset
		frames << fr
	}
	return frames
}

fn parse_code(body []u8, cp []Constant, initial_locals []VTypeInfo) !CodeInfo {
	$if debug_cp ? {
		eprintln('parse_code: body=${body.len} initial=${initial_locals.len}')
	}
	mut q := Reader{ data: body }
	mut ci := CodeInfo{ max_stack: int(q.u2()!), max_locals: int(q.u2()!) }
	clen := int(q.u4()!)
	ci.code = q.bytes(clen)!
	hcount := int(q.u2()!)
	for _ in 0 .. hcount {
		start := int(q.u2()!)
		end := int(q.u2()!)
		handler := int(q.u2()!)
		catch_idx := q.u2()!
		catch_type := if catch_idx == 0 { '' } else { cp_class(cp, catch_idx)! }
		ci.handlers << ExceptionHandler{ start_pc: start, end_pc: end, handler_pc: handler, catch_type: catch_type }
	}
	// code attributes: LineNumberTable + StackMapTable
	for _ in 0 .. int(q.u2()!) {
		an := (cp_utf8(cp, q.u2()!)!).s
		n := int(q.u4()!)
		if an == 'LineNumberTable' {
			mut lq := Reader{ data: q.bytes(n)! }
			for _ in 0 .. int(lq.u2()!) {
				pc := int(lq.u2()!)
				line := int(lq.u2()!)
				ci.lines << LineEntry{ pc: pc, line: line }
			}
		} else if an == 'StackMapTable' {
			ci.smframes = parse_stackmap(q.bytes(n)!, cp, initial_locals)!
		} else {
			q.skip(n)!
		}
	}
	return ci
}
