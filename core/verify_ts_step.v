module core

// ts_step applies one instruction's type transition, mutating st. Branch
// targets were pre-collected by the caller. Any shape violation returns a
// verification error.
pub fn (mut vm Vm) ts_step(mut st TsState, rc &RuntimeClass, m &MethodInfo, pc int) ! {
	code := m.code
	op := code[pc]
	at := pc
	ctx := '${rc.name}.${m.name}'
	verr := fn [ctx, at] (msg string) VmError {
		return VmError{ kind: .verification, message: '${ctx}@${at}: ${msg}', offset: at }
	}
	read_u2 := fn [code] (p int) int { return int(u16(code[p]) << 8 | u16(code[p + 1])) }

	// xaload/xastore element type from an array descriptor
	array_elem_types := fn (desc string, ctx string, at int) ![]VType {
		if !desc.starts_with('[') {
			return VmError{ kind: .verification, message: '${ctx}@${at}: array access on non-array ${desc}', offset: at }
		}
		elem := array_element_descriptor(desc)!
		return ts_descriptor_type(elem)
	}

	match op {
		0x00 {} // nop
		0x01 { ts_push(mut st, VType{ tag: .vnull }) } // aconst_null
		0x02...0x08 { ts_push(mut st, ts_int()) } // iconst
		0x09, 0x0a { ts_push(mut st, VType{ tag: .vlong }) } // lconst
		0x0b...0x0d { ts_push(mut st, VType{ tag: .vfloat }) } // fconst
		0x0e, 0x0f { ts_push(mut st, VType{ tag: .vdouble }) } // dconst
		0x10, 0x11 { ts_push(mut st, ts_int()) } // bipush / sipush
		0x12, 0x13, 0x14 { // ldc / ldc_w / ldc2_w
			idx := if op == 0x12 { int(code[at + 1]) } else { read_u2(at + 1) }
			if int(idx) >= rc.class.constants.len {
				return verr('ldc CP index ${idx} out of range')
			}
			c := rc.class.constants[idx]
			match c.kind {
				.integer { ts_push(mut st, ts_int()) }
				.float { ts_push(mut st, VType{ tag: .vfloat }) }
				.string { ts_push(mut st, VType{ tag: .vobj, cls: 'java/lang/String' }) }
				.long { ts_push(mut st, VType{ tag: .vlong }) }
				.double { ts_push(mut st, VType{ tag: .vdouble }) }
				.class { ts_push(mut st, VType{ tag: .vobj, cls: 'java/lang/Class' }) }
				.method_type {
					ts_push(mut st, VType{ tag: .vobj, cls: 'java/lang/invoke/MethodType' })
				}
				.method_handle {
					ts_push(mut st, VType{ tag: .vobj, cls: 'java/lang/invoke/MethodHandle' })
				}
				.dynamic { ts_push(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }) }
				else { return verr('ldc of constant kind ${c.kind} is not verifiable') }
			}
		}
		0x15 { // iload
			vm.ts_locals_check(st, code[at + 1], ts_int(), ctx, at)!
			ts_push(mut st, ts_int())
		}
		0x16 { // lload
			vm.ts_locals_check(st, code[at + 1], VType{ tag: .vlong }, ctx, at)!
			ts_push(mut st, VType{ tag: .vlong })
		}
		0x17 { // fload
			vm.ts_locals_check(st, code[at + 1], VType{ tag: .vfloat }, ctx, at)!
			ts_push(mut st, VType{ tag: .vfloat })
		}
		0x18 { // dload
			vm.ts_locals_check(st, code[at + 1], VType{ tag: .vdouble }, ctx, at)!
			ts_push(mut st, VType{ tag: .vdouble })
		}
		0x19 { // aload
			vm.ts_locals_check(st, code[at + 1], VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			ts_push(mut st, st.locals[code[at + 1]])
		}
		0x1a...0x1d { ts_push(mut st, ts_int()) } // iload_n
		0x1e...0x21 { ts_push(mut st, VType{ tag: .vlong }) } // lload_n
		0x22...0x25 { ts_push(mut st, VType{ tag: .vfloat }) } // fload_n
		0x26...0x29 { ts_push(mut st, VType{ tag: .vdouble }) } // dload_n
		0x2a...0x2d { ts_push(mut st, st.locals[int(op) - 0x2a]) } // aload_n
		0x2e...0x35 { // array loads
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			aref := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			if aref.tag == .vnull {
				return verr('array load on null')
			}
			types := array_elem_types(aref.cls, ctx, at)!
			ts_push(mut st, types[0])
		}
		0x36 { // istore
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			ts_locals_check_store(mut st, code[at + 1], ts_int(), ctx, at)!
		}
		0x37 { // lstore
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_locals_check_store(mut st, code[at + 1], VType{ tag: .vlong }, ctx, at)!
		}
		0x38 { // fstore
			_ = ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_locals_check_store(mut st, code[at + 1], VType{ tag: .vfloat }, ctx, at)!
		}
		0x39 { // dstore
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_locals_check_store(mut st, code[at + 1], VType{ tag: .vdouble }, ctx, at)!
		}
		0x3a { // astore
			av := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			if av.tag == .vuninit || av.tag == .vuninit_this {
				return verr('astore of uninitialized reference')
			}
			ts_locals_check_store(mut st, code[at + 1], av, ctx, at)!
		}
		0x3b...0x3e { // istore_n
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			ts_locals_check_store(mut st, int(op) - 0x3b, ts_int(), ctx, at)!
		}
		0x3f...0x42 { // lstore_n
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_locals_check_store(mut st, int(op) - 0x3f, VType{ tag: .vlong }, ctx, at)!
		}
		0x43...0x46 { // fstore_n
			_ = ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_locals_check_store(mut st, int(op) - 0x43, VType{ tag: .vfloat }, ctx, at)!
		}
		0x47...0x4a { // dstore_n
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_locals_check_store(mut st, int(op) - 0x47, VType{ tag: .vdouble }, ctx, at)!
		}
		0x4b...0x4e { // astore_n
			av := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			if av.tag == .vuninit || av.tag == .vuninit_this {
				return verr('astore of uninitialized reference')
			}
			ts_locals_check_store(mut st, int(op) - 0x4b, av, ctx, at)!
		}
		0x4f...0x56 { // array stores
			// peek the array descriptor BEFORE popping the value
			if st.stack.len < 3 {
				return verr('array store underflow')
			}
			aref := st.stack[st.stack.len - 3]
			if aref.tag != .vobj {
				return verr('array store on null')
			}
			types := array_elem_types(aref.cls, ctx, at)!
			// pop value slots first
			for i := types.len - 1; i >= 0; i-- {
				_ = ts_pop(mut st, types[i], ctx, at)!
			}
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
		}
		0x57 { // pop
			_ = ts_pop(mut st, VType{ tag: .vtop }, ctx, at)!
		}
		0x58 { // pop2 (two cat1 or one cat2)
			_ = ts_pop(mut st, VType{ tag: .vtop }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vtop }, ctx, at)!
		}
		0x59 { // dup (cat1 only)
			if st.stack.len == 0 {
				return verr('dup on empty stack')
			}
			v := st.stack[st.stack.len - 1]
			if v.tag == .vtop || v.tag == .vlong || v.tag == .vdouble {
				return verr('dup of category-2 value')
			}
			ts_push(mut st, v)
		}
		0x5a { // dup_x1 (two cat1)
			if st.stack.len < 2 || st.stack[st.stack.len - 2].tag == .vtop {
				return verr('dup_x1 shape violation')
			}
			b := st.stack[st.stack.len - 1]
			a := st.stack[st.stack.len - 2]
			st.stack[st.stack.len - 2] = b
			st.stack[st.stack.len - 1] = a
			ts_push(mut st, b)
		}
		0x5b { // dup_x2 (three cat1, or cat2 under one cat1)
			if st.stack.len < 3 {
				return verr('dup_x2 shape violation')
			}
			v := st.stack[st.stack.len - 1]
			if v.tag == .vtop || v.tag == .vlong || v.tag == .vdouble {
				return verr('dup_x2 of category-2 value')
			}
			// insert v below the lower two slots
			c := st.stack[st.stack.len - 1]
			b := st.stack[st.stack.len - 2]
			a := st.stack[st.stack.len - 3]
			st.stack[st.stack.len - 3] = c
			st.stack[st.stack.len - 2] = a
			st.stack[st.stack.len - 1] = b
			ts_push(mut st, c)
		}
		0x5c { // dup2 (two cat1 or one cat2)
			if st.stack.len < 2 {
				return verr('dup2 shape violation')
			}
			top := st.stack[st.stack.len - 1]
			if top.tag == .vtop {
				// one cat2 value in slots [-2,-1]
				v := st.stack[st.stack.len - 2]
				ts_push(mut st, v)
				ts_push(mut st, VType{ tag: .vtop })
			} else {
				a := st.stack[st.stack.len - 2]
				b := st.stack[st.stack.len - 1]
				ts_push(mut st, a)
				ts_push(mut st, b)
			}
		}
		0x5d, 0x5e { // dup2_x1 / dup2_x2 — cat1-only shape checks
			need := if op == 0x5d { 3 } else { 4 }
			if st.stack.len < need {
				return verr('dup2_x shape violation')
			}
			for i in 0 .. need {
				if st.stack[st.stack.len - 1 - i].tag == .vtop {
					return verr('dup2_x category-2 form not modeled')
				}
			}
			mut vals := []VType{len: need}
			for i in 0 .. need {
				vals[need - 1 - i] = st.stack[st.stack.len - 1 - i]
			}
			// vals = [v1, v2, ..., vn]; dup2 duplicates v(n-1), vn below vn
			// result order: v2..vn, v1..vn for dup2_x2 analog
			if op == 0x5d {
				// [a, b, c] -> [b, c, a, b, c]
				st.stack[st.stack.len - 3] = vals[1]
				st.stack[st.stack.len - 2] = vals[2]
				st.stack << vals[0]
				st.stack << vals[1]
				st.stack << vals[2]
			} else {
				// [a, b, c, d] -> [c, d, a, b, c, d]
				st.stack[st.stack.len - 4] = vals[2]
				st.stack[st.stack.len - 3] = vals[3]
				st.stack[st.stack.len - 2] = vals[0]
				st.stack[st.stack.len - 1] = vals[1]
				st.stack << vals[2]
				st.stack << vals[3]
			}
		}
		0x5f { // swap (two cat1)
			if st.stack.len < 2 || st.stack[st.stack.len - 2].tag == .vtop {
				return verr('swap shape violation')
			}
			a := st.stack[st.stack.len - 2]
			b := st.stack[st.stack.len - 1]
			st.stack[st.stack.len - 2] = b
			st.stack[st.stack.len - 1] = a
		}
		0x60, 0x64, 0x68, 0x6c, 0x70, 0x74, 0x78, 0x7a, 0x7c, 0x7e, 0x80, 0x82 { // int arith
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, ts_int())
		}
		0x61, 0x65, 0x69, 0x6d, 0x71, 0x75, 0x79, 0x7b, 0x7d, 0x7f, 0x81, 0x83 { // long arith
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_push(mut st, VType{ tag: .vlong })
		}
		0x62, 0x66, 0x6a, 0x6e, 0x72, 0x76 { // float arith
			_ = ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_push(mut st, VType{ tag: .vfloat })
		}
		0x63, 0x67, 0x6b, 0x6f, 0x73, 0x77 { // double arith
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_push(mut st, VType{ tag: .vdouble })
		}
		0x85 {
			ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, VType{ tag: .vlong })
		} // i2l
		0x86 {
			ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, VType{ tag: .vfloat })
		} // i2f
		0x87 {
			ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, VType{ tag: .vdouble })
		} // i2d
		0x88 {
			ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_push(mut st, ts_int())
		} // l2i
		0x89 {
			ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_push(mut st, VType{ tag: .vfloat })
		} // l2f
		0x8a {
			ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_push(mut st, VType{ tag: .vdouble })
		} // l2d
		0x8b {
			ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_push(mut st, ts_int())
		} // f2i
		0x8c {
			ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_push(mut st, VType{ tag: .vlong })
		} // f2l
		0x8d {
			ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_push(mut st, VType{ tag: .vdouble })
		} // f2d
		0x8e {
			ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_push(mut st, ts_int())
		} // d2i
		0x8f {
			ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_push(mut st, VType{ tag: .vlong })
		} // d2l
		0x90 {
			ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_push(mut st, VType{ tag: .vfloat })
		} // d2f
		0x91 {
			ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, ts_int())
		} // i2b
		0x92 {
			ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, ts_int())
		} // i2c
		0x93 {
			ts_pop(mut st, ts_int(), ctx, at)!
			ts_push(mut st, ts_int())
		} // i2s
		0x94 { // lcmp
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
			ts_push(mut st, ts_int())
		}
		0x95, 0x96 { // fcmpl / fcmpg
			_ = ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vfloat }, ctx, at)!
			ts_push(mut st, ts_int())
		}
		0x97, 0x98 { // dcmpl / dcmpg
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
			ts_push(mut st, ts_int())
		}
		0x99...0x9e { // ifeq..ifle
			_ = ts_pop(mut st, ts_int(), ctx, at)!
		}
		0x9f...0xa4 { // if_icmp*
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			_ = ts_pop(mut st, ts_int(), ctx, at)!
		}
		0xa5, 0xa6 { // if_acmpeq / if_acmpne
			_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
		}
		0xa7 { // goto — no fall-through
		}
		0xa8, 0xa9, 0xc9 { // jsr / ret / jsr_w — invalid >= 51
			return verr('jsr/ret are invalid in class files >= 51')
		}
		0xaa, 0xab { // switches
			_ = ts_pop(mut st, ts_int(), ctx, at)!
		}
		0xac, 0xae { // ireturn / freturn
			_ = ts_pop(mut st, ts_int(), ctx, at)!
		}
		0xad { // lreturn
			_ = ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
		}
		0xaf { // dreturn
			_ = ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
		}
		0xb0 { // areturn
			d := parse_method_descriptor(m.descriptor)!
			want := ts_descriptor_type(d.ret)
			_ = ts_pop(mut st, want[0], ctx, at)!
		}
		0xb1 { // return
			if st.stack.len != 0 {
				return verr('return with non-empty stack')
			}
		}
		0xb2, 0xb3 { // getstatic / putstatic
			mut frc := rc
			e := vm.cp_resolved(mut frc, u16(read_u2(at + 1)))!
			ft := e.ft or { return verr('field constant did not resolve') }
			ftypes := ts_descriptor_type(ft.desc)
			if op == 0xb2 {
				ts_push(mut st, ftypes[0])
			} else {
				for i := ftypes.len - 1; i >= 0; i-- {
					_ = ts_pop(mut st, ftypes[i], ctx, at)!
				}
			}
		}
		0xb4, 0xb5 { // getfield / putfield
			mut frc := rc
			e := vm.cp_resolved(mut frc, u16(read_u2(at + 1)))!
			ft := e.ft or { return verr('field constant did not resolve') }
			ftypes := ts_descriptor_type(ft.desc)
			if op == 0xb4 {
				// receiver: uninit_this accepted (JVMS); null accepted
				_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
				ts_push(mut st, ftypes[0])
			} else {
				for i := ftypes.len - 1; i >= 0; i-- {
					_ = ts_pop(mut st, ftypes[i], ctx, at)!
				}
				_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			}
		}
		0xb6, 0xb7, 0xb8, 0xb9 { // invokes
			mut vrc := rc
			e := vm.cp_resolved(mut vrc, u16(read_u2(at + 1)))!
			md := e.md or { return verr('method constant did not resolve') }
			ts_pop_args(mut st, md.arg_kinds, ctx, at)!
			if op != 0xb8 {
				recv := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
				if recv.tag == .vuninit && e.name != '<init>' {
					return verr('invoke on uninitialized reference')
				}
				if recv.tag == .vuninit_this && m.name != '<init>' {
					return verr('invoke on uninitialized this outside <init>')
				}
				// <init> completion initializes every copy of the reference
				if e.name == '<init>' && recv.tag == .vuninit {
					mut ncls := rc.name
					if nrc := e.nrc {
						ncls = nrc.name
					}
					ts_uninit_replace(mut st, recv, VType{ tag: .vobj, cls: ncls })
				}
				if e.name == '<init>' && recv.tag == .vuninit_this {
					ts_uninit_replace(mut st, recv, VType{ tag: .vobj, cls: rc.name })
				}
			}
			if md.ret != 'V' {
				ts_push(mut st, ts_descriptor_type(md.ret)[0])
			}
		}
		0xba { // invokedynamic
			mut vrc := rc
			e := vm.cp_resolved(mut vrc, u16(read_u2(at + 1)))!
			md := e.md or { return verr('indy constant did not resolve') }
			ts_pop_args(mut st, md.arg_kinds, ctx, at)!
			if md.ret != 'V' {
				ts_push(mut st, ts_descriptor_type(md.ret)[0])
			}
		}
		0xbb { // new
			idx := read_u2(at + 1)
			cls_name := rc.class.constants[idx].s
			ts_push(mut st, VType{ tag: .vuninit, cls: cls_name, upc: at })
		}
		0xbc { // newarray
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			atype := code[at + 1]
			desc := match atype {
				4 { '[Z' }
				5 { '[C' }
				6 { '[F' }
				7 { '[D' }
				8 { '[B' }
				9 { '[S' }
				10 { '[I' }
				11 { '[J' }
				else { return verr('bad newarray atype ${atype}') }
			}
			ts_push(mut st, VType{ tag: .vobj, cls: desc })
		}
		0xbd { // anewarray
			idx := read_u2(at + 1)
			_ = ts_pop(mut st, ts_int(), ctx, at)!
			cls_name := rc.class.constants[idx].s
			// array of cls_name: '[L...;' or nested '[[' for array components
			comp := if cls_name.starts_with('[') { '[' + cls_name } else { '[L${cls_name};' }
			ts_push(mut st, VType{ tag: .vobj, cls: comp })
		}
		0xbe { // arraylength
			_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			ts_push(mut st, ts_int())
		}
		0xbf { // athrow
			exc := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			if exc.tag == .vnull {
				return verr('athrow of null')
			}
			if exc.tag == .vuninit || exc.tag == .vuninit_this {
				return verr('athrow of uninitialized reference')
			}
			// check handler frames covering at accept this exception type
			for h in m.handlers {
				if at < h.start_pc || at >= h.end_pc || h.catch_type.len == 0 {
					continue
				}
				if exc.tag == .vobj && !vm.rc_is_instance_checked(exc.cls, h.catch_type) {
					return verr('athrow ${exc.cls} not caught by handler ${h.catch_type}')
				}
			}
		}
		0xc0 { // checkcast
			idx := read_u2(at + 1)
			cls_name := rc.class.constants[idx].s
			v := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			if v.tag == .vuninit || v.tag == .vuninit_this {
				return verr('checkcast of uninitialized reference')
			}
			// checkcast is a runtime check — the static type need not be
			// assignable to the target (the value may be a subtype)
			ts_push(mut st, VType{ tag: .vobj, cls: cls_name })
		}
		0xc1 { // instanceof
			_ = read_u2(at + 1)
			_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			ts_push(mut st, ts_int())
		}
		0xc2, 0xc3 { // monitorenter / exit — both pop the object
			v := ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
			if v.tag == .vuninit || v.tag == .vuninit_this {
				return verr('monitor op on uninitialized reference')
			}
		}
		0xc4 { // wide
			wop := code[at + 1]
			match wop {
				0x15, 0x16, 0x17, 0x18, 0x19 {
					n := read_u2(at + 2)
					match wop {
						0x15 {
							vm.ts_locals_check(st, n, ts_int(), ctx, at)!
							ts_push(mut st, ts_int())
						}
						0x16 {
							vm.ts_locals_check(st, n, VType{ tag: .vlong }, ctx, at)!
							ts_push(mut st, VType{ tag: .vlong })
						}
						0x17 {
							vm.ts_locals_check(st, n, VType{ tag: .vfloat }, ctx, at)!
							ts_push(mut st, VType{ tag: .vfloat })
						}
						0x18 {
							vm.ts_locals_check(st, n, VType{ tag: .vdouble }, ctx, at)!
							ts_push(mut st, VType{ tag: .vdouble })
						}
						else {
							vm.ts_locals_check(st, n, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
							ts_push(mut st, st.locals[n])
						}
					}
				}
				0x36, 0x37, 0x38, 0x39, 0x3a {
					n := read_u2(at + 2)
					match wop {
						0x37 {
							ts_pop(mut st, VType{ tag: .vlong }, ctx, at)!
							ts_locals_check_store(mut st, n, VType{ tag: .vlong }, ctx, at)!
						}
						0x39 {
							ts_pop(mut st, VType{ tag: .vdouble }, ctx, at)!
							ts_locals_check_store(mut st, n, VType{ tag: .vdouble }, ctx, at)!
						}
						else {
							ts_pop(mut st, ts_int(), ctx, at)!
							ts_locals_check_store(mut st, n, ts_int(), ctx, at)!
						}
					}
				}
				0x84 {
					n := read_u2(at + 2)
					vm.ts_locals_check(st, n, ts_int(), ctx, at)!
				}
				else { return verr('bad wide opcode 0x${wop:02x}') }
			}
		}
		0xc5 { // multianewarray
			idx := read_u2(at + 1)
			dims := int(code[at + 3])
			cls_name := rc.class.constants[idx].s
			for _ in 0 .. dims {
				_ = ts_pop(mut st, ts_int(), ctx, at)!
			}
			ts_push(mut st, VType{ tag: .vobj, cls: cls_name })
		}
		0xc6, 0xc7 { // ifnull / ifnonnull
			_ = ts_pop(mut st, VType{ tag: .vobj, cls: 'java/lang/Object' }, ctx, at)!
		}
		else {}
	}
}

// rc_is_instance_checked is rc_is_instance with a resolution-failure guard
// (unresolvable names — e.g. array classes of unloaded element types — are
// treated leniently to avoid false rejections).
fn (mut vm Vm) rc_is_instance_checked(cls string, target string) bool {
	if cls == target || target == 'java/lang/Object' {
		return true
	}
	orc := vm.resolve_class_relaxed(cls) or { return true }
	return vm.rc_is_instance(orc, target)
}
