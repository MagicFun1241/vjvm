module core

// Structural + type-state verification (JVMS §4.10).
//
// Structural pass: opcode operand lengths, branch targets, exception-table
// ranges, switch shape.
//
// Type-state pass (verify_typestate): a dataflow checker over verification
// types using the declared StackMapTable frames. At every declared frame the
// incoming state must be assignable to the declared state; analysis then
// continues with the DECLARED state (no LC-supertype merges, no fixed point —
// each frame is analyzed once, so the walk is linear and terminating).

const verify_operand_len_table = [
	// indexed by opcode; operand byte count (0 for no-immediate ops)
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x00-0x0f
	1,
	2,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x10-0x1d
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x1e-0x2d
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x2e-0x35
	1,
	1,
	1,
	1,
	1,
	1,
	1,
	1,
	1,
	1,
	1,
	1,
	1, // 0x36-0x42
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x43-0x4e
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x4f-0x56
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x57-0x5f
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x60-0x6f
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x70-0x7b
	0,
	0,
	0,
	0,
	0,
	0, // 0x7c-0x81
	0,
	0, // 0x82-0x83
	2, // 0x84 iinc
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0, // 0x85-0x90
	0,
	0,
	0,
	0,
	0, // 0x91-0x95
	0,
	0,
	0,
	0, // 0x96-0x99
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2, // 0x9a-0xa7 (if..goto)
	0,
	0,
	0,
	0,
	0, // 0xa8-0xac
	0,
	0,
	0,
	0,
	0, // 0xad-0xb1
	2,
	2,
	2,
	2,
	2,
	2,
	2,
	2, // 0xb2-0xb9
	4, // 0xba invokedynamic
	2,
	1,
	2,
	0,
	0,
	2,
	2, // 0xbb-0xc1
	0,
	0, // 0xc2-0xc3
	-2, // 0xc4 wide (variable)
	3,
	2,
	2,
	4,
	4, // 0xc5-0xc9
]

// operand byte counts for the opcodes verify scans (sparse form)
fn opcode_operand_len(op u8) int {
	return match op {
		0x10 { 1 } // bipush
		0x11 { 2 } // sipush
		0x12 { 1 } // ldc (one-byte CP index)
		0x13, 0x14 { 2 } // ldc_w, ldc2_w
		0x15...0x19 { 1 }
		0x36...0x3a { 1 }
		0x84 { 2 } // iinc
		0xa7, 0x99...0xa6, 0xa9 { 2 }
		0xa8 { 2 } // jsr
		0xaa, 0xab { -1 } // variable (aligned) — handled specially
		0xb2...0xb8, 0xbb, 0xbd, 0xc0, 0xc1 { 2 }
		0xb9, 0xba { 4 } // invokeinterface / invokedynamic: u2 idx + u1 + u1
		0xbc { 1 } // newarray atype
		0xc4 { -2 } // wide — variable
		0xc5 { 3 } // multianewarray
		0xc6, 0xc7 { 2 }
		0xc8, 0xc9 { 4 }
		else { 0 } // incl. monitorenter/exit (0xc2/0xc3), athrow, returns
	}
}

// verify_method_code scans a method's bytecode for structural problems.
pub fn verify_method_code(rc_name string, m &MethodInfo) ! {
	code := m.code
	clen := code.len
	mut pc := 0
	for pc < clen {
		op := code[pc]
		at := pc
		op_len := opcode_operand_len(op)
		match op_len {
			-1 {
				// tableswitch / lookupswitch: skip their operands safely
				if op == 0xaa || op == 0xab {
					mut p := pc + 1
					p += (4 - (p % 4)) % 4
					if op == 0xaa {
						// default, low, high
						if p + 12 > clen {
							return VmError{ kind: .verification, message: '${rc_name}.${m.name}: truncated tableswitch', offset: at }
						}
						low := i64(i32(u32(code[p + 4]) << 24 | u32(code[p + 5]) << 16 | u32(code[p + 6]) << 8 | u32(code[p + 7])))
						high := i64(i32(u32(code[p + 8]) << 24 | u32(code[p + 9]) << 16 | u32(code[p + 10]) << 8 | u32(code[p + 11])))
						if high < low {
							return VmError{ kind: .verification, message: '${rc_name}.${m.name}: tableswitch high < low', offset: at }
						}
						p += 12
						p += int((high - low + 1)) * 4
					} else {
						if p + 8 > clen {
							return VmError{ kind: .verification, message: '${rc_name}.${m.name}: truncated lookupswitch', offset: at }
						}
						npairs := int(u32(code[p + 4]) << 24 | u32(code[p + 5]) << 16 | u32(code[p + 6]) << 8 | u32(code[p + 7]))
						p += 8
						p += npairs * 8
					}
					if p > clen {
						return VmError{ kind: .verification, message: '${rc_name}.${m.name}: switch operands overrun code', offset: at }
					}
					pc = p
					continue
				}
				// wide
				if pc + 1 >= clen {
					return VmError{ kind: .verification, message: '${rc_name}.${m.name}: truncated wide', offset: at }
				}
				wop := code[pc + 1]
				mut inc := 3
				if wop == 0x84 {
					inc = 5 // iinc wide: 2 idx + 2 const
				}
				if pc + 1 + inc > clen {
					return VmError{ kind: .verification, message: '${rc_name}.${m.name}: truncated wide operand', offset: at }
				}
				pc += 1 + inc
				continue
			}
			else {
				if op_len > 0 && pc + op_len >= clen {
					return VmError{ kind: .verification, message: '${rc_name}.${m.name}: truncated bytecode at ${at}', offset: at }
				}
			}
		}
		// branch target validation
		if op == 0xa7 || op == 0xa8 || op in [0x99, 0x9a, 0x9b, 0x9c, 0x9d, 0x9e, 0x9f, 0xa0, 0xa1,
			0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xc6, 0xc7] {
			off := int(i16(u16(code[pc + 1]) << 8 | u16(code[pc + 2])))
			target := at + off
			if target < 0 || target >= clen {
				return VmError{ kind: .verification, message: '${rc_name}.${m.name}: branch target ${target} out of range', offset: at }
			}
		} else if op == 0xc8 || op == 0xc9 {
			off := int(i32(u32(code[pc + 1]) << 24 | u32(code[pc + 2]) << 16 | u32(code[pc + 3]) << 8 | u32(code[pc + 4])))
			target := at + off
			if target < 0 || target >= clen {
				return VmError{ kind: .verification, message: '${rc_name}.${m.name}: wide branch target ${target} out of range', offset: at }
			}
		}
		pc += 1 + if op_len > 0 { op_len } else { 0 }
	}
	// exception table
	for h in m.handlers {
		if h.start_pc > clen || h.end_pc > clen || h.handler_pc >= clen || h.start_pc > h.end_pc {
			return VmError{ kind: .verification, message: '${rc_name}.${m.name}: exception handler out of range', offset: -1 }
		}
	}
}

// verify_class runs structural checks over all methods of a class, plus the
// type-state dataflow pass when frames are present.
pub fn (mut vm Vm) verify_class(rc &RuntimeClass) ! {
	for i in 0 .. rc.class.methods.len {
		m := &rc.class.methods[i]
		if m.code.len == 0 {
			continue
		}
		verify_method_code(rc.name, m)!
		if rc.class.major >= 51 {
			vm.vm_verify_method_typestate(rc, m)!
		}
	}
}
