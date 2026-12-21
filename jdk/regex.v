module jdk

import vjvm.core

// java.util.regex: Pattern/Matcher over the core backtracking engine
// (core/regex.v). Compiled programs cache on VmState.regex_cache, keyed by
// '<flags>:<pattern>'.

fn re_compiled_ts(mut vm core.Vm, mut ts &core.ThreadState, pattern string, flags int) !&core.Regex {
	key := '${flags}:${pattern}'
	if r := vm.inner.regex_cache[key] {
		return r
	}
	r := core.regex_compile(pattern, flags) or {
		return vm.throw_java(mut ts, 'java/util/regex/PatternSyntaxException', err.msg())
	}
	vm.inner.regex_cache[key] = r
	return r
}

// re_char_seq_units reads any CharSequence argument as UTF-16 units.
fn re_char_seq_units(mut vm core.Vm, v core.JavaValue, mut ts &core.ThreadState) ![]u16 {
	if core.is_null(v) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'null CharSequence')
	}
	o := vm.heap(v.ref)!
	if o.kind == .string {
		return o.units
	}
	r := vm.invoke_virtual_dispatch(v.ref, o.class_name, none, 'toString', '()Ljava/lang/String;', [], mut ts)!
	if core.is_null(r) {
		return []u16{}
	}
	return vm.string_units(r.ref)!
}

// re_alloc_pattern allocates a Pattern instance with pattern/flags slots.
fn re_alloc_pattern(mut vm core.Vm, pattern string, flags int) !core.JavaValue {
	ref := vm.alloc_instance('java/util/regex/Pattern', 2)!
	rc := vm.resolve_class('java/util/regex/Pattern')!
	pstr := core.reference_value(vm.alloc_string_uninterned(core.string_to_units(pattern))!)
	vm.set_inst_slot(rc, ref, 'pattern:Ljava/lang/String;', pstr)!
	vm.set_inst_slot(rc, ref, 'flags:I', core.int_value(flags))!
	return core.reference_value(ref)
}

// re_fullmatch_string: String.matches-style whole-input match.
fn re_fullmatch_string(mut vm core.Vm, mut ts &core.ThreadState, s string, pattern string) !bool {
	r := re_compiled_ts(mut vm, mut ts, pattern, 0)!
	units := core.string_to_units(s)
	m := core.regex_match_at(r, units, 0) or { return false }
	return m.start == 0 && m.end == units.len
}

// re_replace_string: String.replaceAll / replaceFirst.
fn re_replace_string(mut vm core.Vm, mut ts &core.ThreadState, s string, pattern string, repl string, maxn int) !string {
	r := re_compiled_ts(mut vm, mut ts, pattern, 0)!
	return core.re_replace(r, core.string_to_units(s), repl, maxn)
}

// re_split_string: String.split / Pattern.split semantics (limit: 0 drops
// trailing empties, >0 caps the split count, <0 keeps trailing empties).
fn re_split_string(mut vm core.Vm, mut ts &core.ThreadState, units []u16, pattern string, limit int) ![][]u16 {
	r := re_compiled_ts(mut vm, mut ts, pattern, 0)!
	mut segs := [][]u16{}
	mut seg_start := 0
	mut pos := 0
	mut found := 0
	for pos <= units.len && (limit <= 0 || found < limit - 1) {
		m := core.regex_find(r, units, pos) or { break }
		if m.end == m.start {
			// zero-width match: a boundary only if past the segment start
			if m.start > seg_start {
				segs << units[seg_start..m.start]
				seg_start = m.start
			}
			pos = m.start + 1
		} else {
			segs << units[seg_start..m.start]
			seg_start = m.end
			pos = m.end
		}
		found++
	}
	segs << units[seg_start..]
	if limit == 0 {
		for segs.len > 1 && segs[segs.len - 1].len == 0 {
			segs.delete(segs.len - 1)
		}
	}
	return segs
}

fn re_matcher_state(mut vm core.Vm, mut ts &core.ThreadState, r core.ObjectRef) !&core.MatcherState {
	o := vm.heap(r)!
	st := o.jmatch or {
		return vm.throw_java(mut ts, 'java/lang/IllegalStateException', 'no matcher state')
	}
	return st
}

fn re_lookup_regex(mut vm core.Vm, st &core.MatcherState) !&core.Regex {
	return vm.inner.regex_cache[st.pat_key] or {
		return core.VmError{ kind: .runtime, message: 'regex program not cached', offset: -1 }
	}
}

fn re_check_valid(mut vm core.Vm, mut ts &core.ThreadState, st &core.MatcherState) ! {
	if !st.valid {
		return vm.throw_java(mut ts, 'java/lang/IllegalStateException', 'No match found')
	}
}

// re_caps_text extracts capture i from matcher state ('' when unset).
fn re_caps_text(st &core.MatcherState, i int) string {
	if 2 * i + 1 >= st.caps.len {
		return ''
	}
	s := st.caps[2 * i]
	e := st.caps[2 * i + 1]
	if s < 0 || e <= s {
		return ''
	}
	return core.units_to_string(st.text[s..e])
}

// --------------------------------------------------------------------------
// Registration
// --------------------------------------------------------------------------

pub fn register_regex(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/regex/Pattern'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('pattern', 'Ljava/lang/String;'), core.jdk_field('flags', 'I')]
	)
	vm.register_jdk_class(
		name:    'java/util/regex/Matcher'
		super_c: 'java/lang/Object'
	)
	vm.register_jdk_class(core.jdk_class('java/util/regex/PatternSyntaxException', 'java/lang/IllegalArgumentException'))
	register_pattern_natives(mut vm)
	register_matcher_natives(mut vm)
}

fn register_pattern_natives(mut vm core.Vm) {
	vm.register_native('java/util/regex/Pattern', 'compile', '(Ljava/lang/String;)Ljava/util/regex/Pattern;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			pattern := vm.string_of_ref(args[0].ref)!
			return re_alloc_pattern(mut vm, pattern, 0)!
		})
	vm.register_native('java/util/regex/Pattern', 'compile', '(Ljava/lang/String;I)Ljava/util/regex/Pattern;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			pattern := vm.string_of_ref(args[0].ref)!
			return re_alloc_pattern(mut vm, pattern, int(args[1].i))!
		})
	vm.register_native('java/util/regex/Pattern', 'matches', '(Ljava/lang/String;Ljava/lang/CharSequence;)Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			regex := vm.string_of_ref(args[0].ref)!
			s := vm.string_of_ref(args[1].ref)!
			return core.bool_value(re_fullmatch_string(mut vm, mut ctx.thread, s, regex)!)
		})
	vm.register_native('java/util/regex/Pattern', 'quote', '(Ljava/lang/String;)Ljava/lang/String;',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			s := vm.string_of_ref(args[0].ref)!
			quoted := '\\Q' + s.replace('\\', '\\\\').replace('$', '\\$') + '\\E'
			return vm.new_java_string(core.string_to_units(quoted))!
		})
	vm.register_native('java/util/regex/Pattern', 'matcher', '(Ljava/lang/CharSequence;)Ljava/util/regex/Matcher;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/regex/Pattern')!
			pstr := vm.inst_slot(rc, ctx.receiver, 'pattern:Ljava/lang/String;')!
			pflags := vm.inst_slot(rc, ctx.receiver, 'flags:I') or { core.int_value(0) }
			pattern := vm.string_of_ref(pstr.ref)!
			flags := int(pflags.i)
			re_compiled_ts(mut vm, mut ctx.thread, pattern, flags)!
			units := re_char_seq_units(mut vm, args[0], mut ctx.thread)!
			mref := vm.alloc_instance('java/util/regex/Matcher', 0)!
			mut mo := vm.heap(mref)!
			mo.jmatch = &core.MatcherState{
				pat:     ctx.receiver
				pat_key: '${flags}:${pattern}'
				text:    units
			}
			return core.reference_value(mref)
		})
	vm.register_native('java/util/regex/Pattern', 'pattern', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/regex/Pattern')!
			return vm.inst_slot(rc, ctx.receiver, 'pattern:Ljava/lang/String;')!
		})
	vm.register_native('java/util/regex/Pattern', 'flags', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/regex/Pattern')!
			return vm.inst_slot(rc, ctx.receiver, 'flags:I') or { core.int_value(0) }
		})
	register_pattern_split(mut vm)
}

fn register_pattern_split(mut vm core.Vm) {
	for d in ['(Ljava/lang/CharSequence;)[Ljava/lang/String;',
		'(Ljava/lang/CharSequence;I)[Ljava/lang/String;'] {
		dd := d
		vm.register_native('java/util/regex/Pattern', 'split', dd,
			fn [dd] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/regex/Pattern')!
				pstr := vm.inst_slot(rc, ctx.receiver, 'pattern:Ljava/lang/String;')!
				pflags := vm.inst_slot(rc, ctx.receiver, 'flags:I') or { core.int_value(0) }
				pattern := vm.string_of_ref(pstr.ref)!
				flags := int(pflags.i)
				if flags != 0 {
					return core.VmError{ kind: .unsupported, message: 'Pattern.split with flags unsupported', offset: -1 }
				}
				units := re_char_seq_units(mut vm, args[0], mut ctx.thread)!
				mut limit := 0
				if dd.contains('I)') {
					limit = int(args[1].i)
				}
				segs := re_split_string(mut vm, mut ctx.thread, units, pattern, limit)!
				arr := vm.alloc_array(.reference, 'Ljava/lang/String;', segs.len)!
				mut ao := vm.heap(arr)!
				for i, s in segs {
					ao.arr[i] = core.reference_value(vm.alloc_string_uninterned(s)!)
				}
				return core.reference_value(arr)
			})
	}
}

fn register_matcher_natives(mut vm core.Vm) {
	m := 'java/util/regex/Matcher'
	vm.register_native(m, 'matches', '()Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			r := re_lookup_regex(mut vm, st)!
			if mm := core.regex_match_at(r, st.text, 0) {
				if mm.start == 0 && mm.end == st.text.len {
					st.start = mm.start
					st.end = mm.end
					st.caps = mm.caps
					st.valid = true
					return core.bool_value(true)
				}
			}
			return core.bool_value(false)
		})
	vm.register_native(m, 'find', '()Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			r := re_lookup_regex(mut vm, st)!
			from := if st.pos > st.text.len { st.text.len } else { st.pos }
			if mm := core.regex_find(r, st.text, from) {
				st.start = mm.start
				st.end = mm.end
				st.caps = mm.caps
				st.valid = true
				st.pos = if mm.end == mm.start { mm.end + 1 } else { mm.end }
				return core.bool_value(true)
			}
			return core.bool_value(false)
		})
	vm.register_native(m, 'group', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			return vm.new_java_string(core.string_to_units(re_caps_text(st, 0)))!
		})
	vm.register_native(m, 'group', '(I)Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			g := int(args[0].i)
			if g < 0 || 2 * g + 1 >= st.caps.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'No group ${g}')
			}
			return vm.new_java_string(core.string_to_units(re_caps_text(st, g)))!
		})
	vm.register_native(m, 'groupCount', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			r := re_lookup_regex(mut vm, st)!
			return core.int_value(r.ngroups)
		})
	vm.register_native(m, 'start', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			return core.int_value(st.start)
		})
	vm.register_native(m, 'end', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			return core.int_value(st.end)
		})
	vm.register_native(m, 'start', '(I)I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			g := int(args[0].i)
			if g < 0 || 2 * g + 1 >= st.caps.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'No group ${g}')
			}
			return core.int_value(st.caps[2 * g])
		})
	vm.register_native(m, 'end', '(I)I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			g := int(args[0].i)
			if g < 0 || 2 * g + 1 >= st.caps.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'No group ${g}')
			}
			return core.int_value(st.caps[2 * g + 1])
		})
	vm.register_native(m, 'reset', '()Ljava/util/regex/Matcher;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			st.pos = 0
			st.valid = false
			return core.reference_value(ctx.receiver)
		})
	vm.register_native(m, 'reset', '(Ljava/lang/CharSequence;)Ljava/util/regex/Matcher;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			st.text = re_char_seq_units(mut vm, args[0], mut ctx.thread)!
			st.pos = 0
			st.valid = false
			return core.reference_value(ctx.receiver)
		})
	register_matcher_replace(mut vm)
	register_matcher_append(mut vm)
}

fn register_matcher_replace(mut vm core.Vm) {
	m := 'java/util/regex/Matcher'
	for name in ['replaceAll', 'replaceFirst'] {
		nm := name
		vm.register_native(m, nm, '(Ljava/lang/String;)Ljava/lang/String;',
			fn [nm] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
				r := re_lookup_regex(mut vm, st)!
				repl := vm.string_of_ref(args[0].ref)!
				maxn := if nm == 'replaceFirst' { 1 } else { 0 }
				out := core.re_replace(r, st.text, repl, maxn)
				return vm.new_java_string(core.string_to_units(out))!
			})
	}
}

fn register_matcher_append(mut vm core.Vm) {
	m := 'java/util/regex/Matcher'
	vm.register_native(m, 'appendReplacement', '(Ljava/lang/StringBuffer;Ljava/lang/String;)Ljava/util/regex/Matcher;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			re_check_valid(mut vm, mut ctx.thread, st)!
			if core.is_null(args[0]) {
				return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'null StringBuffer')
			}
			repl := vm.string_of_ref(args[1].ref)!
			mm := core.ReMatch{ start: st.start, end: st.end, caps: st.caps }
			expanded := core.units_to_string(core.re_expand_replacement(core.string_to_units(repl), st.text, mm))
			seg := core.units_to_string(st.text[st.append_pos..st.start]) + expanded
			append_sb(mut vm, mut ctx.thread, args[0], seg)!
			st.append_pos = st.end
			return core.reference_value(ctx.receiver)
		})
	vm.register_native(m, 'appendTail', '(Ljava/lang/StringBuffer;)Ljava/util/regex/Matcher;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut st := re_matcher_state(mut vm, mut ctx.thread, ctx.receiver)!
			if st.append_pos < st.text.len {
				append_sb(mut vm, mut ctx.thread, args[0], core.units_to_string(st.text[st.append_pos..]))!
			}
			st.append_pos = st.text.len
			return core.reference_value(ctx.receiver)
		})
}

// append_sb appends a V string to a StringBuffer via its append native.
fn append_sb(mut vm core.Vm, mut ts &core.ThreadState, sb core.JavaValue, s string) ! {
	so := vm.heap(sb.ref)!
	arg := core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
	vm.invoke_instance_by_name(so.class_name, 'append', '(Ljava/lang/String;)Ljava/lang/StringBuffer;', sb.ref, [
		arg,
	], mut ts)!
}
