module core

import math

// The interpreter: frame execution loop covering the full JVM instruction
// set for class files >= 51 (jsr/ret excluded, per JVMS they are invalid
// there). Java exceptions flow through vm.throw_in_frame; non-Java errors
// propagate to the embedder.

const newarray_kinds = [
	ValueKind.boolean, // 4 T_BOOLEAN
	ValueKind.char, // 5 T_CHAR
	ValueKind.float, // 6 T_FLOAT
	ValueKind.double, // 7 T_DOUBLE
	ValueKind.byte, // 8 T_BYTE
	ValueKind.short, // 9 T_SHORT
	ValueKind.int, // 10 T_INT
	ValueKind.long, // 11 T_LONG
]!

const newarray_descs = ['Z', 'C', 'F', 'D', 'B', 'S', 'I', 'J']!

@[inline]
fn (mut f Frame) push_val(v JavaValue) {
	if is_cat2(v.kind) {
		f.push_cat2(v)
	} else {
		f.push_cat1(v)
	}
}

// throw_frame_java refreshes the frame's stack snapshot (offset+line) and
// constructs a Java exception — snapshot updates happen only at exception
// construction points, not per opcode.
fn (mut vm Vm) throw_frame_java(mut f Frame, mut ts &ThreadState, class_name string, message string) VmError {
	vm.note_pc(f, mut ts)
	return vm.throw_java(mut ts, class_name, message)
}

fn (mut vm Vm) note_pc(f &Frame, mut ts &ThreadState) {
	if ts.frames.len > 0 {
		mut s := &ts.frames[ts.frames.len - 1]
		s.offset = f.at
		s.line = line_for(f.m, f.at)
	}
}

fn (mut f Frame) branch_s16() !int {
	off := i16(f.r16()!)
	return f.at + int(off)
}

fn (mut f Frame) branch_s32() !int {
	v := f.r32()!
	return f.at + int(i32(v))
}

fn (mut f Frame) r32i() !i64 {
	v := f.r32()!
	return i64(i32(v))
}

fn (mut vm Vm) pop_args(mut f Frame, kinds []ValueKind) ![]JavaValue {
	if kinds.len == 0 {
		return empty_java_args
	}
	mut out := []JavaValue{len: kinds.len}
	for i := kinds.len - 1; i >= 0; i-- {
		if is_cat2(kinds[i]) {
			out[i] = f.pop_cat2()!
		} else {
			out[i] = f.pop()!
		}
		// operands carry their computed kind (int for boolean/byte/char/short
		// arithmetic); retag to the declared descriptor kind
		if kinds[i] != .reference && out[i].kind != kinds[i] {
			out[i].kind = kinds[i]
		}
	}
	return out
}

// resolve_ldc implements ldc/ldc_w/ldc2_w constant resolution.
fn (mut vm Vm) resolve_ldc(jc JavaClass, idx u16) !JavaValue {
	if int(idx) >= jc.constants.len {
		return VmError{ kind: .format, message: 'ldc index out of range', offset: -1 }
	}
	c := jc.constants[idx]
	match c.kind {
		.integer { return int_value_i64(c.i) }
		.long { return long_value(c.i) }
		.float { return float_value(f32(c.f)) }
		.double { return double_value(c.f) }
		.string { return reference_value(vm.intern_units(c.units)!) }
		.class { return reference_value(vm.class_mirror(c.s)!) }
		.dynamic { return vm.resolve_condy(jc, c) }
		else {
			return VmError{ kind: .unsupported, message: 'ldc of constant kind ${c.kind} (index ${idx}) is not supported', offset: -1 }
		}
	}
}

fn (mut vm Vm) resolve_condy(jc JavaClass, c Constant) !JavaValue {
	// CONSTANT_Dynamic: resolve through its bootstrap method. Support only
	// ConstantBootstraps.nullConstant (the one javac emits for harmless ldc).
	if int(c.a) >= jc.bootstraps.len {
		return VmError{ kind: .linkage, message: 'condy bootstrap index out of range', offset: -1 }
	}
	bm := jc.bootstraps[c.a]
	if int(bm.handle) >= jc.constants.len {
		return VmError{ kind: .linkage, message: 'condy handle index out of range', offset: -1 }
	}
	h := jc.constants[bm.handle]
	if h.kind == .method_handle && h.cls == 'java/lang/invoke/ConstantBootstraps'
		&& h.s == 'nullConstant' {
		return null_value()
	}
	return VmError{ kind: .unsupported, message: 'condy bootstrap ${h.cls}.${h.s} is not supported', offset: -1 }
}

pub fn float_to_java_int(x f64) i64 {
	if math.is_nan(x) {
		return 0
	}
	if x >= 2147483647.0 {
		return 2147483647
	}
	if x <= -2147483648.0 {
		return -2147483648
	}
	return i64(x)
}

pub fn float_to_java_long(x f64) i64 {
	if math.is_nan(x) {
		return 0
	}
	if x >= 9223372036854775807.0 {
		return 9223372036854775807
	}
	if x <= -9223372036854775808.0 {
		return i64(-9223372036854775808)
	}
	return i64(x)
}

const long_min = i64(-9223372036854775808)

// shared zero-arg slice: natives only read args, so one immutable empty
// slice replaces a per-call allocation
const empty_java_args = []JavaValue{}

// execute_frame runs one method frame to completion. Returns the method's
// return value; Java exceptions propagate as VmError{java_throw} after
// in-frame dispatch failed and frame monitors were released.
pub fn (mut vm Vm) execute_frame(mut f Frame, mut ts &ThreadState) !JavaValue {
	ts.frames << FrameSnapshot{ class: f.rc.name, method: f.m.name, offset: 0, line: line_for(f.m, 0) }
	defer {
		ts.frames.pop()
	}
	code_len := f.m.code.len
	code := f.m.code
	for {
		if f.pc >= code_len {
			return VmError{
				kind:    .verification
				message: 'pc ran past end of code in ${f.rc.name}.${f.m.name}'
				offset:  f.at
			}
		}
		op := code[f.pc]
		f.at = f.pc
		f.pc++
		// loop-level operand-length guard (mirrors the verifier): validated
		// ops may fetch immediates below with plain indexing; variable-length
		// ops (-1/-2) keep the bounds-checked r8/r16/r32 path
		ol := opcode_operand_len(op)
		if ol > 0 && f.pc + ol > code_len {
			return VmError{ kind: .verification, message: 'truncated bytecode in ${f.rc.name}.${f.m.name}', offset: f.at }
		}
		$if debug_vm ? {
			if f.stack.len < 8 {
				eprintln('SMALL STACK op=${op:02x} m=${f.m.name} slen=${f.stack.len} llen=${f.locals.len} sp=${f.sp} pc=${f.pc}')
			}
		}
		match op {
			0x00 {} // nop
			0x01 { f.stack[f.sp] = null_value(); f.sp++ } // aconst_null
			0x02...0x08 {
				f.stack[f.sp] = int_value_i64(i64(op) - 3)
				f.sp++
			} // iconst_m1..5
			0x09 {
				f.stack[f.sp] = long_value(0)
				f.stack[f.sp + 1] = pad_value()
				f.sp += 2
			}
			0x0a {
				f.stack[f.sp] = long_value(1)
				f.stack[f.sp + 1] = pad_value()
				f.sp += 2
			}
			0x0b {
				f.stack[f.sp] = float_value(f32(0.0))
				f.sp++
			}
			0x0c {
				f.stack[f.sp] = float_value(f32(1.0))
				f.sp++
			}
			0x0d {
				f.stack[f.sp] = float_value(f32(2.0))
				f.sp++
			}
			0x0e {
				f.stack[f.sp] = double_value(0.0)
				f.stack[f.sp + 1] = pad_value()
				f.sp += 2
			}
			0x0f {
				f.stack[f.sp] = double_value(1.0)
				f.stack[f.sp + 1] = pad_value()
				f.sp += 2
			}
			0x10 {
				b := code[f.pc]
				f.pc++
				f.stack[f.sp] = int_value_i64(i64(i8(b)))
				f.sp++
			} // bipush
			0x11 {
				v := (u16(code[f.pc]) << 8) | u16(code[f.pc + 1])
				f.pc += 2
				f.stack[f.sp] = int_value_i64(i64(i16(v)))
				f.sp++
			} // sipush
			0x12 {
				idx := f.r8()!
				v := vm.resolve_ldc(f.rc.class, u16(idx))!
				f.push_val(v)
			}
			0x13, 0x14 { // ldc_w / ldc2_w
				idx := f.r16()!
				v := vm.resolve_ldc(f.rc.class, idx)!
				f.push_val(v)
			}
			0x15 { // iload
				n := int(f.r8()!)
				f.push_val(f.locals[n])
			}
			0x16, 0x18 { // lload / dload
				n := int(f.r8()!)
				f.push_cat2(f.locals[n])
			}
			0x17, 0x19 { // fload / aload
				n := int(f.r8()!)
				f.push_cat1(f.locals[n])
			}
			0x1a...0x1d {
				f.stack[f.sp] = f.locals[int(op) - 0x1a]
				f.sp++
			} // iload_n
			0x1e...0x21 {
				f.stack[f.sp] = f.locals[int(op) - 0x1e]
				f.stack[f.sp + 1] = pad_value()
				f.sp += 2
			} // lload_n
			0x22...0x25 {
				f.stack[f.sp] = f.locals[int(op) - 0x22]
				f.sp++
			} // fload_n
			0x26...0x29 {
				f.stack[f.sp] = f.locals[int(op) - 0x26]
				f.stack[f.sp + 1] = pad_value()
				f.sp += 2
			} // dload_n
			0x2a...0x2d {
				f.stack[f.sp] = f.locals[int(op) - 0x2a]
				f.sp++
			} // aload_n
			0x2e...0x35 { // *aload
				idx := f.pop()!
				aref := f.pop()!
				if is_null(aref) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'array load on null')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				mut o := vm.heap(aref.ref)!
				if int(idx.i) < 0 || int(idx.i) >= o.arr.len {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArrayIndexOutOfBoundsException', 'Index ${idx.i} out of bounds for length ${o.arr.len}')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				v := o.arr[int(idx.i)]
				f.push_val(v)
			}
			0x36 { // istore
				n := int(f.r8()!)
				f.locals[n] = f.pop()!
			}
			0x37, 0x39 { // lstore / dstore
				n := int(f.r8()!)
				f.locals[n] = f.pop_cat2()!
			}
			0x38, 0x3a { // fstore / astore
				n := int(f.r8()!)
				f.locals[n] = f.pop()!
			}
			0x3b...0x3e {
				f.sp--
				f.locals[int(op) - 0x3b] = f.stack[f.sp]
			} // istore_n
			0x3f...0x42 {
				f.sp -= 2
				f.locals[int(op) - 0x3f] = f.stack[f.sp]
			} // lstore_n
			0x43...0x46 {
				f.sp--
				f.locals[int(op) - 0x43] = f.stack[f.sp]
			} // fstore_n
			0x47...0x4a {
				f.sp -= 2
				f.locals[int(op) - 0x47] = f.stack[f.sp]
			} // dstore_n
			0x4b...0x4e {
				f.sp--
				f.locals[int(op) - 0x4b] = f.stack[f.sp]
			} // astore_n
			0x4f...0x56 { // *astore
				mut v := f.pop()!
				if op == 0x50 || op == 0x52 { // lastore / dastore
					v = f.pop_cat2()!
				}
				idx := f.pop()!
				aref := f.pop()!
				if is_null(aref) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'array store on null')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				mut o := vm.heap(aref.ref)!
				if int(idx.i) < 0 || int(idx.i) >= o.arr.len {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArrayIndexOutOfBoundsException', 'Index ${idx.i} out of bounds for length ${o.arr.len}')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				match op {
					0x4f { o.arr[int(idx.i)] = int_value_i64(jint(v.i)) } // iastore
					0x50 { o.arr[int(idx.i)] = long_value(v.i) } // lastore
					0x51 { o.arr[int(idx.i)] = float_value(f32(v.f)) } // fastore
					0x52 { o.arr[int(idx.i)] = double_value(v.f) } // dastore
					0x53 { // aastore
						store_target := if o.elem_desc[0] == `L` {
							descriptor_internal_name(o.elem_desc)
						} else {
							o.elem_desc
						}
						if !is_null(v) && !vm.ref_is_instance(v.ref, store_target)! {
							e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArrayStoreException', '${vm.class_name_of(v.ref)} stored into ${o.elem_desc} array')
							if vm.throw_in_frame(mut f, e, mut ts)! {
								continue
							}
							return e
						}
						o.arr[int(idx.i)] = v
					}
					0x54 { o.arr[int(idx.i)] = int_value_i64(jbyte(v.i)) } // bastore
					0x55 { o.arr[int(idx.i)] = char_value(u16(v.i)) } // castore
					0x56 { o.arr[int(idx.i)] = short_value(i16(v.i)) } // sastore
					else {}
				}
			}
			0x57 {
				_ = f.pop()!
			} // pop
			0x58 {
				_ = f.pop_cat2()!
			} // pop2
			0x59 { // dup
				v := f.stack[f.sp - 1]
				f.push_cat1(v)
			}
			0x5a { // dup_x1
				b := f.stack[f.sp - 1]
				a := f.stack[f.sp - 2]
				f.stack[f.sp - 2] = b
				f.stack[f.sp - 1] = a
				f.push_cat1(b)
			}
			0x5b { // dup_x2
				c := f.stack[f.sp - 1]
				a := f.stack[f.sp - 3]
				b := f.stack[f.sp - 2]
				f.stack[f.sp - 3] = c
				f.stack[f.sp - 2] = a
				f.stack[f.sp - 1] = b
				f.push_cat1(c)
			}
			0x5c { // dup2
				a := f.stack[f.sp - 2]
				b := f.stack[f.sp - 1]
				f.push_cat1(a)
				f.push_cat1(b)
			}
			0x5d { // dup2_x1
				a := f.stack[f.sp - 3]
				b := f.stack[f.sp - 2]
				c := f.stack[f.sp - 1]
				f.stack[f.sp - 3] = b
				f.stack[f.sp - 2] = c
				f.push_cat1(a)
				f.push_cat1(b)
				f.push_cat1(c)
			}
			0x5e { // dup2_x2
				a := f.stack[f.sp - 4]
				b := f.stack[f.sp - 3]
				c := f.stack[f.sp - 2]
				d := f.stack[f.sp - 1]
				f.stack[f.sp - 4] = c
				f.stack[f.sp - 3] = d
				f.stack[f.sp - 2] = a
				f.stack[f.sp - 1] = b
				f.push_cat1(c)
				f.push_cat1(d)
			}
			0x5f { // swap
				a := f.stack[f.sp - 2]
				b := f.stack[f.sp - 1]
				f.stack[f.sp - 2] = b
				f.stack[f.sp - 1] = a
			}
			0x60 { // iadd
				f.sp -= 2
				a := f.stack[f.sp]
				b := f.stack[f.sp + 1]
				f.stack[f.sp] = int_value_i64(jint(a.i + b.i))
				f.sp++
			}
			0x61 { // ladd
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i + b.i))
			}
			0x62 { // fadd
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(float_value(f32(a.f) + f32(b.f)))
			}
			0x63 { // dadd
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(double_value(a.f + b.f))
			}
			0x64 { // isub
				f.sp -= 2
				a := f.stack[f.sp]
				b := f.stack[f.sp + 1]
				f.stack[f.sp] = int_value_i64(jint(a.i - b.i))
				f.sp++
			}
			0x65 { // lsub
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i - b.i))
			}
			0x66 { // fsub
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(float_value(f32(a.f) - f32(b.f)))
			}
			0x67 { // dsub
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(double_value(a.f - b.f))
			}
			0x68 { // imul
				f.sp -= 2
				a := f.stack[f.sp]
				b := f.stack[f.sp + 1]
				f.stack[f.sp] = int_value_i64(jint(a.i * b.i))
				f.sp++
			}
			0x69 { // lmul
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i * b.i))
			}
			0x6a { // fmul
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(float_value(f32(a.f) * f32(b.f)))
			}
			0x6b { // dmul
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(double_value(a.f * b.f))
			}
			0x6c { // idiv
				b := f.pop()!
				a := f.pop()!
				if b.i == 0 {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArithmeticException', '/ by zero')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				// i64 division of jint values cannot overflow; jint() restores
				// the MIN_VALUE/-1 wrap
				f.push_cat1(int_value_i64(jint(a.i / b.i)))
			}
			0x6d { // ldiv
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				if b.i == 0 {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArithmeticException', '/ by zero')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				r := if a.i == long_min && b.i == -1 { a.i } else { a.i / b.i }
				f.push_cat2(long_value(r))
			}
			0x6e { // fdiv
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(float_value(f32(a.f) / f32(b.f)))
			}
			0x6f { // ddiv
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(double_value(a.f / b.f))
			}
			0x70 { // irem
				b := f.pop()!
				a := f.pop()!
				if b.i == 0 {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArithmeticException', '/ by zero')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				f.push_cat1(int_value_i64(jint(a.i % b.i)))
			}
			0x71 { // lrem
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				if b.i == 0 {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ArithmeticException', '/ by zero')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				f.push_cat2(long_value(a.i % b.i))
			}
			0x72, 0x73 { // frem / drem (C fmod = Java semantics)
				if op == 0x72 {
					b := f.pop()!
					a := f.pop()!
					f.push_cat1(float_value(f32(math.fmod(a.f, b.f))))
				} else {
					b := f.pop_cat2()!
					a := f.pop_cat2()!
					f.push_cat2(double_value(math.fmod(a.f, b.f)))
				}
			}
			0x74 { // ineg
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(-a.i)))
			}
			0x75 { // lneg
				a := f.pop_cat2()!
				f.push_cat2(long_value(-a.i))
			}
			0x76 { // fneg
				a := f.pop()!
				f.push_cat1(float_value(-f32(a.f)))
			}
			0x77 { // dneg
				a := f.pop_cat2()!
				f.push_cat2(double_value(-a.f))
			}
			0x78 { // ishl
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(a.i << (b.i & 31))))
			}
			0x79 { // lshl
				b := f.pop()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i << (b.i & 63)))
			}
			0x7a { // ishr
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(a.i >> (b.i & 31))))
			}
			0x7b { // lshr
				b := f.pop()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i >> (b.i & 63)))
			}
			0x7c { // iushr
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(i64(u32(a.i) >> (b.i & 31)))))
			}
			0x7d { // lushr
				b := f.pop()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(i64(u64(a.i) >> (b.i & 63))))
			}
			0x7e { // iand
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(a.i & b.i)))
			}
			0x7f { // land
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i & b.i))
			}
			0x80 { // ior
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(a.i | b.i)))
			}
			0x81 { // lor
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i | b.i))
			}
			0x82 { // ixor
				b := f.pop()!
				a := f.pop()!
				f.push_cat1(int_value_i64(jint(a.i ^ b.i)))
			}
			0x83 { // lxor
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				f.push_cat2(long_value(a.i ^ b.i))
			}
			0x84 { // iinc
				n := int(code[f.pc])
				c := i8(code[f.pc + 1])
				f.pc += 2
				f.locals[n].i = jint(f.locals[n].i + i64(c))
			}
			0x85 { // i2l
				a := f.pop()!
				f.push_cat2(long_value(a.i))
			}
			0x86 { // i2f
				a := f.pop()!
				f.push_cat1(float_value(f32(a.i)))
			}
			0x87 { // i2d
				a := f.pop()!
				f.push_cat2(double_value(f64(a.i)))
			}
			0x88 { // l2i
				a := f.pop_cat2()!
				f.push_cat1(int_value_i64(jint(a.i)))
			}
			0x89 { // l2f
				a := f.pop_cat2()!
				f.push_cat1(float_value(f32(a.i)))
			}
			0x8a { // l2d
				a := f.pop_cat2()!
				f.push_cat2(double_value(f64(a.i)))
			}
			0x8b { // f2i
				a := f.pop()!
				f.push_cat1(int_value_i64(float_to_java_int(f64(f32(a.f)))))
			}
			0x8c { // f2l
				a := f.pop()!
				f.push_cat2(long_value(float_to_java_long(f64(f32(a.f)))))
			}
			0x8d { // f2d
				a := f.pop()!
				f.push_cat2(double_value(f64(f32(a.f))))
			}
			0x8e { // d2i
				a := f.pop_cat2()!
				f.push_cat1(int_value_i64(float_to_java_int(a.f)))
			}
			0x8f { // d2l
				a := f.pop_cat2()!
				f.push_cat2(long_value(float_to_java_long(a.f)))
			}
			0x90 { // d2f
				a := f.pop_cat2()!
				f.push_cat1(float_value(f32(a.f)))
			}
			0x91 { // i2b
				a := f.pop()!
				f.push_cat1(int_value_i64(jbyte(a.i)))
			}
			0x92 { // i2c
				a := f.pop()!
				f.push_cat1(int_value_i64(jchar(a.i)))
			}
			0x93 { // i2s
				a := f.pop()!
				f.push_cat1(int_value_i64(jshort(a.i)))
			}
			0x94 { // lcmp
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				r := if a.i < b.i {
					-1
				} else if a.i > b.i {
					1
				} else {
					0
				}
				f.push_cat1(int_value(r))
			}
			0x95, 0x96 { // fcmpl / fcmpg
				b := f.pop()!
				a := f.pop()!
				r := fcmp(f32(a.f), f32(b.f), op == 0x95)
				f.push_cat1(int_value(r))
			}
			0x97, 0x98 { // dcmpl / dcmpg
				b := f.pop_cat2()!
				a := f.pop_cat2()!
				r := fcmp(a.f, b.f, op == 0x97)
				f.push_cat1(int_value(r))
			}
			0x99...0x9e { // ifeq..ifle
				f.sp--
				v := f.stack[f.sp]
				off := i16((u16(code[f.pc]) << 8) | u16(code[f.pc + 1]))
				f.pc += 2
				if icmp(op, v.i) {
					f.pc = f.at + int(off)
				}
			}
			0x9f...0xa4 { // if_icmpeq..ifle
				f.sp -= 2
				a := f.stack[f.sp]
				b := f.stack[f.sp + 1]
				off := i16((u16(code[f.pc]) << 8) | u16(code[f.pc + 1]))
				f.pc += 2
				if icmp(op, jint(a.i - b.i)) {
					f.pc = f.at + int(off)
				}
			}
			0xa5, 0xa6 { // if_acmpeq / if_acmpne
				f.sp -= 2
				a := f.stack[f.sp]
				b := f.stack[f.sp + 1]
				off := i16((u16(code[f.pc]) << 8) | u16(code[f.pc + 1]))
				f.pc += 2
				eq := a.ref.id == b.ref.id
				if (op == 0xa5 && eq) || (op == 0xa6 && !eq) {
					f.pc = f.at + int(off)
				}
			}
			0xa7 { // goto
				off := i16((u16(code[f.pc]) << 8) | u16(code[f.pc + 1]))
				f.pc += 2
				f.pc = f.at + int(off)
			}
			0xa8, 0xa9, 0xc9 {
				return VmError{ kind: .verification, message: 'jsr/ret are invalid in class files >= 51 (opcode 0x${op:02x})', offset: f.at }
			}
			0xaa { // tableswitch
				pad := (4 - (f.pc % 4)) % 4
				f.pc += pad
				deflt := f.r32i()!
				low := f.r32i()!
				high := f.r32i()!
				idx := f.pop()!.i
				if idx >= low && idx <= high {
					n := int(idx - low)
					mut off := i64(0)
					for k := 0; k <= n; k++ {
						off = f.r32i()!
					}
					f.pc = f.at + int(off)
				} else {
					f.pc = f.at + int(deflt)
				}
			}
			0xab { // lookupswitch
				pad := (4 - (f.pc % 4)) % 4
				f.pc += pad
				deflt := f.r32i()!
				npairs := int(f.r32i()!)
				idx := f.pop()!
				mut taken := false
				for _ in 0 .. npairs {
					mkey := f.r32i()!
					moff := f.r32i()!
					if mkey == idx.i {
						f.pc = f.at + int(moff)
						taken = true
						break
					}
				}
				if !taken {
					f.pc = f.at + int(deflt)
				}
			}
			0xac { // ireturn
				f.sp--
				return f.stack[f.sp]
			}
			0xad, 0xaf { // lreturn / dreturn
				f.sp -= 2
				return f.stack[f.sp]
			}
			0xae, 0xb0 { // freturn / areturn
				f.sp--
				return f.stack[f.sp]
			}
			0xb1 { // return
				return void_value()
			}
			0xb2 { // getstatic
				mut frc := f.rc
				e := vm.cp_resolved(mut frc, f.r16()!)!
				mut ft := e.ft or {
					return VmError{ kind: .linkage, message: 'getstatic on non-field constant', offset: f.at }
				}
				if !ft.is_static {
					return VmError{ kind: .linkage, message: 'getstatic on instance field', offset: f.at }
				}
				vm.ensure_initialized(mut ft.rc, mut ts)!
				f.push_val(ft.rc.statics[ft.slot])
			}
			0xb3 { // putstatic
				mut frc := f.rc
				e := vm.cp_resolved(mut frc, f.r16()!)!
				mut ft := e.ft or {
					return VmError{ kind: .linkage, message: 'putstatic on non-field constant', offset: f.at }
				}
				if !ft.is_static {
					return VmError{ kind: .linkage, message: 'putstatic on instance field', offset: f.at }
				}
				vm.ensure_initialized(mut ft.rc, mut ts)!
				v := f.pop()!
				ft.rc.statics[ft.slot] = v
			}
			0xb4, 0xb5 { // getfield / putfield
				mut frc := f.rc
				ent := vm.cp_resolved(mut frc, f.r16()!)!
				ft := ent.ft or {
					return VmError{ kind: .linkage, message: 'field access on non-field constant', offset: f.at }
				}
				if ft.is_static {
					return VmError{ kind: .linkage, message: 'field access on static field', offset: f.at }
				}
				if op == 0xb5 {
					v := f.pop()!
					if is_null(f.peek()) {
						exc := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'field write on null object')
						if vm.throw_in_frame(mut f, exc, mut ts)! {
							continue
						}
						return exc
					}
					objv := f.pop()!
					mut o := vm.heap(objv.ref)!
					o.slots[ft.slot] = v
				} else {
					if is_null(f.peek()) {
						exc := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'field read on null object')
						if vm.throw_in_frame(mut f, exc, mut ts)! {
							continue
						}
						return exc
					}
					objv := f.pop()!
					o := vm.heap(objv.ref)!
					f.push_val(o.slots[ft.slot])
				}
			}
			0xb6 { // invokevirtual
				mut frc := f.rc
				ent := vm.cp_resolved(mut frc, f.r16()!)!
				desc := ent.md or {
					return VmError{ kind: .linkage, message: 'invokevirtual on non-method constant', offset: f.at }
				}
				args := vm.pop_args(mut f, desc.arg_kinds)!
				recv := f.pop()!
				if is_null(recv) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'invokevirtual on null receiver')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				// single-entry heap memo: the receiver object is stable, so
				// the per-call RwMutex+map lookup only pays on class change
				if ts.hcache_id != recv.ref.id {
					ts.hcache_obj = vm.heap(recv.ref)!
					ts.hcache_id = recv.ref.id
				}
				o := ts.hcache_obj
				r := vm.invoke_virtual_dispatch(recv.ref, o.class_name, ent, ent.name, ent.desc, args, mut ts) or {
					if vm.throw_in_frame(mut f, err, mut ts)! {
						continue
					}
					return err
				}
				if desc.ret_kind != .void {
					f.push_val(r)
				}
			}
			0xb7 { // invokespecial
				mut frc := f.rc
				ent := vm.cp_resolved(mut frc, f.r16()!)!
				desc := ent.md or {
					return VmError{ kind: .linkage, message: 'invokespecial on non-method constant', offset: f.at }
				}
				args := vm.pop_args(mut f, desc.arg_kinds)!
				recv := f.pop()!
				if is_null(recv) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'invokespecial on null receiver')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				vm.note_pc(f, mut ts)
				// fast path: when the ACC_SUPER remap cannot apply,
				// invoke_special_by_name returns exactly the per-site
				// resolved target — call it without re-resolving
				mut via_ent := false
				mut call_res := JavaValue{}
				mut call_err := ?IError(none)
				if t := ent.mt {
					if ent.name == '<init>' || f.rc.class.access & acc_super == 0 || t.m.access & acc_private != 0 {
						via_ent = true
					} else if nrc := ent.nrc {
						if !is_proper_superclass(f.rc, nrc) {
							via_ent = true
						}
					} else {
						via_ent = true
					}
					if via_ent {
						call_res = vm.call_target(t, recv.ref, args, mut ts) or {
							call_err = err
							JavaValue{}
						}
					}
				}
				if !via_ent {
					nrc := ent.nrc or {
						return VmError{ kind: .linkage, message: 'invokespecial on non-method constant', offset: f.at }
					}
					call_res = vm.invoke_special_by_name(f.rc, nrc, ent.name, ent.desc, recv.ref, args, mut ts) or {
						call_err = err
						JavaValue{}
					}
				}
				if e := call_err {
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				if desc.ret_kind != .void {
					f.push_val(call_res)
				}
			}
			0xb8 { // invokestatic
				mut frc := f.rc
				ent := vm.cp_resolved(mut frc, f.r16()!)!
				desc := ent.md or {
					return VmError{ kind: .linkage, message: 'invokestatic on non-method constant', offset: f.at }
				}
				args := vm.pop_args(mut f, desc.arg_kinds)!
				vm.note_pc(f, mut ts)
				nrc := ent.nrc or {
					return VmError{ kind: .linkage, message: 'invokestatic on non-method constant', offset: f.at }
				}
				mut mt := ?MethodTarget(none)
				if t := ent.mt {
					// synthetic native declarations carry no acc_static; only
					// enforce the check for real bytecode methods
					if t.m.access & acc_static == 0 && t.m.code.len > 0 {
						return VmError{ kind: .linkage, message: 'invokestatic on non-static method ${t.rc.name}.${t.m.name}', offset: f.at }
					}
					mt = t
				}
				if m := mt {
					vm.ensure_initialized(mut m.rc, mut ts)!
					r := vm.call_target(m, null_ref, args, mut ts) or {
						if vm.throw_in_frame(mut f, err, mut ts)! {
							continue
						}
						return err
					}
					if desc.ret_kind != .void {
						f.push_val(r)
					}
					continue
				}
				// no bytecode target — native fallback on the named class chain
				if nf := vm.lookup_native_chain(nrc, ent.name, ent.desc) {
					r2 := vm.call_native_fn(nf, null_ref, args, mut ts) or {
						if vm.throw_in_frame(mut f, err, mut ts)! {
							continue
						}
						return err
					}
					if desc.ret_kind != .void {
						f.push_val(r2)
					}
					continue
				}
				return VmError{ kind: .linkage, message: 'static method not found: ${nrc.name}.${ent.name}${ent.desc}', offset: f.at }
			}
			0xb9 { // invokeinterface
				idx := f.r16()!
				_ = f.r8()! // count
				_ = f.r8()! // zero
				mut frc := f.rc
				ent := vm.cp_resolved(mut frc, idx)!
				desc := ent.md or {
					return VmError{ kind: .linkage, message: 'invokeinterface on non-method constant', offset: f.at }
				}
				args := vm.pop_args(mut f, desc.arg_kinds)!
				recv := f.pop()!
				if is_null(recv) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'invokeinterface on null receiver')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				o := vm.heap(recv.ref)!
				r := vm.invoke_interface_or_virtual(recv.ref, o.class_name, ent, ent.name, ent.desc, args, mut ts) or {
					if vm.throw_in_frame(mut f, err, mut ts)! {
						continue
					}
					return err
				}
				if desc.ret_kind != .void {
					f.push_val(r)
				}
			}
			0xba { // invokedynamic
				idx := f.r16()!
				_ = f.r8()!
				_ = f.r8()!
				c := f.cp(idx)!
				if c.kind != .invoke_dynamic {
					return VmError{ kind: .linkage, message: 'invokedynamic on non-indy constant', offset: f.at }
				}
				desc := parse_method_descriptor(c.desc)!
				args := vm.pop_args(mut f, desc.arg_kinds)!
				vm.note_pc(f, mut ts)
				method_key := '${f.m.name}${f.m.descriptor}'
				r := vm.execute_indy(f.rc, method_key, f.at, c, args, mut ts) or {
					if vm.throw_in_frame(mut f, err, mut ts)! {
						continue
					}
					return err
				}
				if desc.ret_kind != .void {
					f.push_val(r)
				}
			}
			0xbb { // new
				c := f.cp(f.r16()!)!
				if c.kind != .class {
					return VmError{ kind: .linkage, message: 'new on non-class constant', offset: f.at }
				}
				mut rc := vm.resolve_class_for(f.rc.defining_loader, c.s)!
				if rc.is_interface || rc.is_abstract {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/InstantiationError', simple_name(rc.name))
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				vm.ensure_initialized(mut rc, mut ts)!
				ref := vm.alloc_instance(rc.name, rc.layout.len)!
				{
					mut no := vm.heap(ref)!
					no.def_loader = rc.defining_loader
				}
				if rc.name == 'java/lang/String' {
					mut so := vm.heap(ref)!
					so.kind = .string
				}
				f.push_cat1(reference_value(ref))
			}
			0xbc { // newarray
				atype := f.r8()!
				count := f.pop()!
				if count.i < 0 {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NegativeArraySizeException', '${count.i}')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				if atype < 4 || atype > 11 {
					return VmError{ kind: .verification, message: 'bad newarray atype ${atype}', offset: f.at }
				}
				ref := vm.alloc_array(newarray_kinds[atype - 4], newarray_descs[atype - 4], int(count.i))!
				f.push_cat1(reference_value(ref))
			}
			0xbd { // anewarray
				c := f.cp(f.r16()!)!
				if c.kind != .class {
					return VmError{ kind: .linkage, message: 'anewarray on non-class constant', offset: f.at }
				}
				count := f.pop()!
				if count.i < 0 {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NegativeArraySizeException', '${count.i}')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				ref := vm.alloc_array(.reference, 'L${c.s};', int(count.i))!
				f.push_cat1(reference_value(ref))
			}
			0xbe { // arraylength
				aref := f.pop()!
				if is_null(aref) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'arraylength on null')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				mut o := vm.heap(aref.ref)!
				f.push_cat1(int_value(o.arr.len))
			}
			0xbf { // athrow
				v := f.pop()!
				if is_null(v) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'athrow of null')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				e := VmError{ kind: .java_throw, message: 'thrown', exception: v.ref, offset: f.at }
				if vm.throw_in_frame(mut f, e, mut ts)! {
					continue
				}
				return e
			}
			0xc0, 0xc1 { // checkcast / instanceof
				c := f.cp(f.r16()!)!
				if c.kind != .class {
					return VmError{ kind: .linkage, message: 'checkcast/instanceof on non-class constant', offset: f.at }
				}
				v := f.pop()!
				if op == 0xc1 {
					if is_null(v) {
						f.push_cat1(int_value(0))
					} else {
						r := vm.ref_is_instance(v.ref, c.s)!
						f.push_cat1(int_value(if r { 1 } else { 0 }))
					}
				} else {
					if !is_null(v) && !vm.ref_is_instance(v.ref, c.s)! {
						e := vm.throw_frame_java(mut f, mut ts, 'java/lang/ClassCastException', 'class ${vm.class_name_of(v.ref)} cannot be cast to class ${c.s}')
						if vm.throw_in_frame(mut f, e, mut ts)! {
							continue
						}
						return e
					}
					f.push_cat1(v)
				}
			}
			0xc2, 0xc3 { // monitorenter / monitorexit
				v := f.pop()!
				if is_null(v) {
					e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NullPointerException', 'monitor operation on null')
					if vm.throw_in_frame(mut f, e, mut ts)! {
						continue
					}
					return e
				}
				if op == 0xc2 {
					vm.monitor_enter(v.ref, mut ts) or {
						if vm.throw_in_frame(mut f, err, mut ts)! {
							continue
						}
						return err
					}
					f.monitors << v.ref
				} else {
					vm.monitor_exit(v.ref, mut ts) or {
						e := vm.throw_frame_java(mut f, mut ts, 'java/lang/IllegalMonitorStateException', 'monitorexit without ownership')
						if vm.throw_in_frame(mut f, e, mut ts)! {
							continue
						}
						return e
					}
					for i := f.monitors.len - 1; i >= 0; i-- {
						if f.monitors[i].id == v.ref.id {
							f.monitors.delete(i)
							break
						}
					}
				}
			}
			0xc4 { // wide
				wop := f.r8()!
				match wop {
					0x15...0x19 {
						n := int(f.r16()!)
						f.push_val(f.locals[n])
					}
					0x36...0x3a {
						n := int(f.r16()!)
						if wop == 0x37 || wop == 0x39 {
							f.locals[n] = f.pop_cat2()!
						} else {
							f.locals[n] = f.pop()!
						}
					}
					0x84 {
						n := int(f.r16()!)
						cv := i16(f.r16()!)
						f.locals[n].i = jint(f.locals[n].i + i64(cv))
					}
					else {
						return VmError{ kind: .verification, message: 'bad wide opcode 0x${wop:02x}', offset: f.at }
					}
				}
			}
			0xc5 { // multianewarray
				c := f.cp(f.r16()!)!
				dims := int(f.r8()!)
				if c.kind != .class {
					return VmError{ kind: .linkage, message: 'multianewarray on non-class constant', offset: f.at }
				}
				mut counts := []i64{len: dims}
				for i := dims - 1; i >= 0; i-- {
					counts[i] = f.pop()!.i
				}
				mut handled_neg := false
				for cnt in counts {
					if cnt < 0 {
						e := vm.throw_frame_java(mut f, mut ts, 'java/lang/NegativeArraySizeException', '${cnt}')
						if vm.throw_in_frame(mut f, e, mut ts)! {
							handled_neg = true
						} else {
							return e
						}
						break
					}
				}
				if handled_neg {
					continue
				}
				ref := vm.build_multi_array(c.s, counts, 0)!
				f.push_cat1(reference_value(ref))
			}
			0xc6, 0xc7 { // ifnull / ifnonnull
				v := f.pop()!
				t := f.branch_s16()!
				nullv := v.ref.id == 0
				if (op == 0xc6 && nullv) || (op == 0xc7 && !nullv) {
					f.pc = t
				}
			}
			0xc8 { // goto_w
				t := f.branch_s32()!
				f.pc = t
			}
			else {
				return VmError{
					kind:    .unsupported
					message: 'opcode 0x${op:02x} is not implemented'
					class:   f.rc.name
					method:  f.m.name
					offset:  f.at
				}
			}
		}
	}
	return VmError{ kind: .verification, message: 'unreachable frame exit', offset: f.at }
}

fn icmp(op u8, v i64) bool {
	return match op {
		0x99, 0x9f { v == 0 }
		0x9a, 0xa0 { v != 0 }
		0x9b, 0xa1 { v < 0 }
		0x9c, 0xa2 { v >= 0 }
		0x9d, 0xa3 { v > 0 }
		else { v <= 0 }
	}
}

fn fcmp(a f64, b f64, less_on_nan bool) int {
	af := f64(a)
	bf := f64(b)
	if math.is_nan(af) || math.is_nan(bf) {
		return if less_on_nan { -1 } else { 1 }
	}
	if af < bf {
		return -1
	}
	if af > bf {
		return 1
	}
	return 0
}

// build_multi_array constructs nested arrays; counts[depth] is the length at
// this level, deeper levels come from the remaining counts (or null refs).
fn (mut vm Vm) build_multi_array(desc string, counts []i64, depth int) !ObjectRef {
	if depth >= counts.len {
		return ObjectRef{ id: 0 } // null for unspecified deeper dimensions
	}
	elem := array_element_descriptor(desc)!
	elem_kind := field_descriptor_kind(elem)!
	ref := vm.alloc_array(elem_kind, elem, int(counts[depth]))!
	if depth + 1 < counts.len {
		mut o := vm.heap(ref)!
		for i in 0 .. o.arr.len {
			sub := vm.build_multi_array(elem, counts, depth + 1)!
			if sub.id != 0 {
				o.arr[i] = reference_value(sub)
			}
		}
	}
	return ref
}

fn vtype_dbg(vm &Vm, v JavaValue) string {
	if v.kind == .reference {
		o := vm.heap(v.ref) or { return 'ref(${v.ref.id})' }
		return 'ref(${v.ref.id}:${o.class_name})'
	}
	return v.kind.str()
}
