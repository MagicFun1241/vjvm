module core

// debug helper for annotation parse failures (temporary)
fn vm_dbg_anno(idx u16, c &Constant) {
	kind := c.kind
	eprint('DBG anno entry ${idx} kind=${kind}\n')
}

// Runtime-visible annotation parsing (JVMS 4.7.16/4.7.20). Parsed eagerly at
// class-load time; reflective read-back builds proxy instances (jdk/anno.v).

pub enum AnnValKind {
	prim
	str
	cls
	enum_
	anno
	arr
}

pub struct AnnValue {
pub mut:
	kind      AnnValKind
	i         i64 // prim: bool/char/byte/short/int; float/double in f
	f         f64
	s         string // string value | class descriptor | enum constant name
	enum_type string // internal name of the enum type
	anno      ?&AnnotationData
	arr       []&AnnValue
}

pub struct AnnotationData {
pub mut:
	type_name string
	pairs     map[string]&AnnValue
}

// parse_annotations decodes a RuntimeVisibleAnnotations attribute body.
pub fn parse_annotations(body []u8, cp []Constant) ![]AnnotationData {
	mut q := &Reader{ data: body }
	mut out := []AnnotationData{}
	for _ in 0 .. int(q.u2()!) {
		out << parse_annotation_entry(mut q, cp)!
	}
	return out
}

// anno_type_name resolves an annotation type/class element index: modern
// javac writes CONSTANT_Utf8 descriptors ('LTask;', '[I') while older
// toolchains write CONSTANT_Class entries — accept both.
fn anno_type_name(cp []Constant, index u16) !string {
	if int(index) < cp.len && cp[index].kind == .class {
		return cp_class(cp, index)
	}
	if int(index) >= cp.len {
		return VmError{ kind: .format, message: 'annotation type index ${index} out of range', offset: -1 }
	}
	desc := (cp_utf8(cp, index) or { return err }).s
	if desc.starts_with('L') && desc.ends_with(';') {
		return desc[1..desc.len - 1]
	}
	eprint('DBG anno utf8 resolved ${desc}
')
	return desc
}

// parse_annotation_entry decodes one { type_index, pairs } annotation.
pub fn parse_annotation_entry(mut q &Reader, cp []Constant) !AnnotationData {
	type_name := anno_type_name(cp, q.u2()!)!
	mut pairs := map[string]&AnnValue{}
	for _ in 0 .. int(q.u2()!) {
		name := (cp_utf8(cp, q.u2()!)!).s
		pairs[name] = parse_element_value(mut q, cp)!
	}
	return AnnotationData{ type_name: type_name, pairs: pairs }
}

// parse_annotation_default decodes an AnnotationDefault attribute body.
pub fn parse_annotation_default(body []u8, cp []Constant) !&AnnValue {
	mut q := &Reader{ data: body }
	return parse_element_value(mut q, cp)
}

fn anno_prim(c &Constant) !&AnnValue {
	match c.kind {
		.integer { return &AnnValue{ kind: .prim, i: c.i } }
		.long { return &AnnValue{ kind: .prim, i: c.i } }
		.float { return &AnnValue{ kind: .prim, f: f64(c.f) } }
		.double { return &AnnValue{ kind: .prim, f: c.f } }
		.string { return &AnnValue{ kind: .str, s: c.s } }
		else {
			return VmError{ kind: .format, message: 'bad annotation constant kind ${c.kind} (prim)', offset: -1 }
		}
	}
}

// parse_element_value decodes one element_value (JVMS table 4.7.16.1).
pub fn parse_element_value(mut q &Reader, cp []Constant) !&AnnValue {
	tag := q.u1()!
	match tag {
		`s` {
			// modern javac writes a CONSTANT_Utf8 index directly
			sv := (cp_utf8(cp, q.u2()!) or { return err }).s
			return &AnnValue{ kind: .str, s: sv }
		}
		`B`, `C`, `I`, `S`, `Z`, `F`, `D` {
			idx := q.u2()!
			if int(idx) >= cp.len {
				return VmError{ kind: .format, message: 'annotation const index out of range', offset: -1 }
			}
			return anno_prim(&cp[idx])!
		}
		`J` {
			// long constants occupy two CP slots (the value lives in the first)
			idx := q.u2()!
			if int(idx) >= cp.len {
				return VmError{ kind: .format, message: 'annotation const index out of range', offset: -1 }
			}
			return anno_prim(&cp[idx])!
		}
		`e` {
			// dual-form: CONSTANT_Class (older toolchains) or CONSTANT_Utf8
			// descriptor (modern javac) for the enum type name
			etype := anno_type_name(cp, q.u2()!)!
			cname := (cp_utf8(cp, q.u2()!) or { return err }).s
			return &AnnValue{ kind: .enum_, enum_type: etype, s: cname }
		}
		`c` {
			desc := anno_type_name(cp, q.u2()!)!
			return &AnnValue{ kind: .cls, s: desc }
		}
		`@` {
			nested := parse_annotation_entry(mut q, cp)!
			nav := nested
			return &AnnValue{ kind: .anno, anno: &nav }
		}
		`[` {
			mut arr := []&AnnValue{}
			for _ in 0 .. int(q.u2()!) {
				arr << parse_element_value(mut q, cp)!
			}
			return &AnnValue{ kind: .arr, arr: arr }
		}
		else {
			return VmError{ kind: .format, message: 'unknown annotation element tag ${u8(tag)}', offset: -1 }
		}
	}
}

// anno_java_string renders an AnnValue the way Java's toString would for a
// default; used by proxy field display.
pub fn anno_value_to_string(v &AnnValue) string {
	match v.kind {
		.prim {
			if v.s.len > 0 {
				return v.s
			}
			if v.f != 0.0 && v.i == 0 {
				return v.f.str()
			}
			return v.i.str()
		}
		.str { return v.s }
		.cls { return v.s.replace('/', '.') }
		.enum_ { return v.enum_type.replace('/', '.') + '.' + v.s }
		.arr {
			mut out := '{'
			for i, e in v.arr {
				if i > 0 {
					out += ', '
				}
				out += anno_value_to_string(e)
			}
			out += '}'
			return out
		}
		.anno {
			if a := v.anno {
				return '@' + a.type_name.replace('/', '.')
			}
			return '@?'
		}
	}
}
