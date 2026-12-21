module core

// Value model. JavaValue is a tagged scalar/reference union. long and double
// occupy two operand-stack/local slots (JVM category 2) inside frames but are
// stored as single values in the heap and the public API. JVM `int` values are
// kept sign-extended in `i` (i64); arithmetic must truncate via jint().

pub enum ValueKind {
	void
	int
	long
	float
	double
	boolean
	byte
	char
	short
	reference
}

pub struct ObjectRef {
pub:
	id u64
}

pub const null_ref = ObjectRef{ id: 0 }

pub struct JavaValue {
pub mut:
	kind ValueKind
	i    i64
	f    f64
	ref  ObjectRef
}

// is_cat2 reports whether the kind occupies two JVM slots (long/double).
@[inline]
pub fn is_cat2(k ValueKind) bool { return k == .long || k == .double }

// is_numeric reports whether the kind is a primitive scalar.
@[inline]
pub fn is_numeric(k ValueKind) bool {
	return k in [.int, .long, .float, .double, .boolean, .byte, .char, .short]
}

// jint truncates to JVM int semantics (i32 wrap).
@[inline]
pub fn jint(x i64) i64 { return i64(i32(x)) }

// jchar zero-extends to JVM char (u16).
@[inline]
pub fn jchar(x i64) i64 { return i64(u16(x)) }

// jshort sign-extends to JVM short (i16).
@[inline]
pub fn jshort(x i64) i64 { return i64(i16(x)) }

// jbyte sign-extends to JVM byte (i8).
@[inline]
pub fn jbyte(x i64) i64 { return i64(i8(x)) }

// zero_value returns the default value for a kind.
pub fn zero_value(k ValueKind) JavaValue {
	return match k {
		.float { JavaValue{ kind: .float, f: 0.0 } }
		.double { JavaValue{ kind: .double, f: 0.0 } }
		.void { JavaValue{ kind: .void } }
		else { JavaValue{ kind: k, i: 0, ref: null_ref } }
	}
}

// void_value is the unit value for void returns.
pub fn void_value() JavaValue { return JavaValue{ kind: .void } }

// int_value boxes a V int.
pub fn int_value(v int) JavaValue { return JavaValue{ kind: .int, i: i64(v) } }

// int_value_i64 truncates an i64 to JVM int semantics.
pub fn int_value_i64(v i64) JavaValue { return JavaValue{ kind: .int, i: jint(v) } }

// long_value boxes a JVM long.
pub fn long_value(v i64) JavaValue { return JavaValue{ kind: .long, i: v } }

// float_value boxes a JVM float.
pub fn float_value(v f32) JavaValue { return JavaValue{ kind: .float, f: f64(v) } }

// double_value boxes a JVM double.
pub fn double_value(v f64) JavaValue { return JavaValue{ kind: .double, f: v } }

// bool_value boxes a JVM boolean.
pub fn bool_value(v bool) JavaValue { return JavaValue{ kind: .boolean, i: if v { 1 } else { 0 } } }

// char_value boxes a JVM char.
pub fn char_value(v u16) JavaValue { return JavaValue{ kind: .char, i: i64(v) } }

// byte_value boxes a JVM byte.
pub fn byte_value(v i8) JavaValue { return JavaValue{ kind: .byte, i: i64(v) } }

// short_value boxes a JVM short.
pub fn short_value(v i16) JavaValue { return JavaValue{ kind: .short, i: i64(v) } }

// null_value is the null reference.
pub fn null_value() JavaValue { return JavaValue{ kind: .reference, ref: null_ref } }

// reference_value wraps an ObjectRef.
pub fn reference_value(r ObjectRef) JavaValue { return JavaValue{ kind: .reference, ref: r } }

// is_null reports whether the value is a null reference.
@[inline]
pub fn is_null(v JavaValue) bool { return v.kind != .reference || v.ref.id == 0 }

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------

pub enum ErrorKind {
	io
	format
	verification
	linkage
	runtime
	unsupported
	native
	uncaught
	java_throw
	exit
}

// VmError is the single error type of the library. It doubles as the carrier
// for in-flight Java exceptions (.java_throw inside the interpreter, .uncaught
// once they escape to the embedder) and for System.exit (.exit).
pub struct VmError {
pub:
	kind      ErrorKind
	message   string
	class     string
	method    string
	offset    int
	exception ?ObjectRef
	exit_code int
}

// new_error builds a simple VmError with offset -1.
pub fn new_error(kind ErrorKind, message string) VmError {
	return VmError{ kind: kind, message: message, offset: -1 }
}

// msg implements IError.
pub fn (e VmError) msg() string { return e.str() }

// code implements IError (exit code for .exit, 0 otherwise).
pub fn (e VmError) code() int { return e.exit_code }

// str renders the error with class/method/offset context.
pub fn (e VmError) str() string {
	mut s := '${e.kind}: ${e.message}'
	if e.class.len > 0 {
		s += ' [${e.class}'
		if e.method.len > 0 {
			s += '.${e.method}'
		}
		s += ']'
	}
	if e.offset >= 0 {
		s += ' at bytecode offset ${e.offset}'
	}
	return s
}

// is_java reports whether the error carries a Java exception.
@[inline]
pub fn (e VmError) is_java() bool {
	return e.kind in [.java_throw, .uncaught] && e.exception != none
}

// ---------------------------------------------------------------------------
// Descriptors
// ---------------------------------------------------------------------------

pub struct MethodDesc {
pub mut:
	args      []string
	ret       string
	arg_kinds []ValueKind
	ret_kind  ValueKind
}

// primitive_kind maps a descriptor char to its ValueKind.
pub fn primitive_kind(c u8) !ValueKind {
	return match c {
		`Z` { .boolean }
		`B` { .byte }
		`C` { .char }
		`S` { .short }
		`I` { .int }
		`J` { .long }
		`F` { .float }
		`D` { .double }
		else {
			return VmError{ kind: .format, message: 'bad type descriptor character "${c.ascii_str()}"', offset: -1 }
		}
	}
}

// parse_method_descriptor parses e.g. '(IJ[Ljava/lang/String;)V'.
pub fn parse_method_descriptor(desc string) !MethodDesc {
	if desc.len < 3 || desc[0] != `(` {
		return VmError{ kind: .format, message: 'malformed method descriptor ${desc}', offset: -1 }
	}
	mut d := MethodDesc{ ret_kind: .void }
	mut i := 1
	for i < desc.len && desc[i] != `)` {
		start := i
		mut is_array := false
		for i < desc.len && desc[i] == `[` {
			is_array = true
			i++
		}
		if i >= desc.len {
			return VmError{ kind: .format, message: 'truncated descriptor ${desc}', offset: -1 }
		}
		c := desc[i]
		mut kind := ValueKind.int
		if c == `L` {
			for i < desc.len && desc[i] != `;` {
				i++
			}
			if i >= desc.len {
				return VmError{ kind: .format, message: 'unterminated L-type in ${desc}', offset: -1 }
			}
			i++
			kind = .reference
		} else {
			kind = primitive_kind(c)!
			i++
		}
		if is_array {
			kind = .reference
		}
		t := desc[start..i]
		d.args << t
		d.arg_kinds << kind
	}
	if i >= desc.len || desc[i] != `)` {
		return VmError{ kind: .format, message: 'missing ) in ${desc}', offset: -1 }
	}
	i++
	ret_start := i
	if i >= desc.len {
		return VmError{ kind: .format, message: 'missing return type in ${desc}', offset: -1 }
	}
	ret_c := desc[i]
	if ret_c == `V` {
		d.ret = 'V'
		d.ret_kind = .void
	} else {
		// array return types: skip all '[' levels, then L or primitive
		for i < desc.len && desc[i] == `[` {
			i++
		}
		if i >= desc.len {
			return VmError{ kind: .format, message: 'truncated return type in ${desc}', offset: -1 }
		}
		rc2 := desc[i]
		mut kind := ValueKind.int
		if rc2 == `L` {
			for i < desc.len && desc[i] != `;` {
				i++
			}
			if i >= desc.len {
				return VmError{ kind: .format, message: 'unterminated return type in ${desc}', offset: -1 }
			}
			kind = .reference
		} else {
			kind = primitive_kind(rc2)!
		}
		d.ret = desc[ret_start..i + 1]
		d.ret_kind = kind
	}
	return d
}

// field_descriptor_kind returns the ValueKind a field/array element descriptor
// holds (reference for L-types and array types).
pub fn field_descriptor_kind(desc string) !ValueKind {
	if desc == '' {
		return VmError{ kind: .format, message: 'empty descriptor', offset: -1 }
	}
	if desc[0] == `L` || desc[0] == `[` {
		return .reference
	}
	return primitive_kind(desc[0])
}

// descriptor_internal_name strips L...; to the internal class name.
pub fn descriptor_internal_name(desc string) string {
	if desc.len > 1 && desc[0] == `L` && desc[desc.len - 1] == `;` {
		return desc[1..desc.len - 1]
	}
	return desc
}

// array_element_descriptor strips one '[' level: '[I' -> 'I',
// '[[Ljava/lang/String;' -> '[Ljava/lang/String;'.
pub fn array_element_descriptor(desc string) !string {
	if desc.len < 2 || desc[0] != `[` {
		return VmError{ kind: .format, message: 'not an array descriptor: ${desc}', offset: -1 }
	}
	return desc[1..]
}

// kind_desc renders the descriptor char for a kind.
pub fn kind_desc(k ValueKind) string {
	return match k {
		.void { 'V' }
		.int { 'I' }
		.long { 'J' }
		.float { 'F' }
		.double { 'D' }
		.boolean { 'Z' }
		.byte { 'B' }
		.char { 'C' }
		.short { 'S' }
		.reference { 'Ljava/lang/Object;' }
	}
}
