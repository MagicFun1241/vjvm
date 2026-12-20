module vjvm

// java.util subset: ArrayList, HashMap, HashSet, iterators, Objects, Arrays,
// Collections. HashMap/HashSet keep V-side state in HeapObject.jmap; keys use
// exact encodings for primitives/strings and Java equals()/hashCode() for
// user classes. Iteration order intentionally differs from HotSpot.

// --------------------------------------------------------------------------
// Key handling
// --------------------------------------------------------------------------

fn (mut vm Vm) map_key_encode(mut ts &ThreadState, v JavaValue) !MapKey {
	if is_null(v) {
		return MapKey{ enc: 'K:null', hash: jint(0) }
	}
	if v.kind != .reference {
		enc := '${v.kind}:${v.i}'
		return MapKey{ enc: enc, hash: java_string_hash(string_to_units(enc)) }
	}
	o := vm.heap(v.ref)!
	if o.kind == .string {
		enc := 'S:${units_key(o.units)}'
		return MapKey{ enc: enc, hash: java_string_hash(o.units) }
	}
	// user key: hashCode/equals go through dispatch
	h := vm.java_hash_value('Ljava/lang/Object;', v, mut ts)!
	return MapKey{ enc: '', hash: jint(h) }
}

struct MapKey {
	enc  string
	hash i64
}

fn (mut vm Vm) map_key_eq(mut ts &ThreadState, a MapKey, ka JavaValue, b MapEntry) !bool {
	if a.enc.len > 0 || b.key_enc.len > 0 {
		return a.enc == b.key_enc
	}
	if ka.ref.id == b.key.id {
		return true
	}
	return vm.component_equals('Ljava/lang/Object;', reference_value(b.key), ka, mut ts)!
}

struct MapEntryOpt {
	found bool
	entry MapEntry
}

fn (mut vm Vm) jmap_get_entry(mut ts &ThreadState, m &JavaMap, key JavaValue) !MapEntryOpt {
	mk := vm.map_key_encode(mut ts, key)!
	if mk.enc.len > 0 {
		bucket := m.buckets[mk.hash] or { return MapEntryOpt{} }
		for e in bucket {
			if e.key_enc == mk.enc {
				return MapEntryOpt{ found: true, entry: e }
			}
		}
		return MapEntryOpt{}
	}
	bucket := m.buckets[mk.hash] or { return MapEntryOpt{} }
	for e in bucket {
		if vm.map_key_eq(mut ts, mk, key, e)! {
			return MapEntryOpt{ found: true, entry: e }
		}
	}
	return MapEntryOpt{}
}

fn (mut vm Vm) jmap_put(mut ts &ThreadState, mut m &JavaMap, key JavaValue, val JavaValue) !JavaValue {
	mk := vm.map_key_encode(mut ts, key)!
	mut bucket := m.buckets[mk.hash] or { []MapEntry{} }
	for i, e in bucket {
		if (mk.enc.len > 0 && e.key_enc == mk.enc) || (mk.enc.len == 0 && vm.map_key_eq(mut ts, mk, key, e)!) {
			old := e.val
			bucket[i].val = val.ref
			m.buckets[mk.hash] = bucket
			return reference_value(old)
		}
	}
	bucket << MapEntry{ key_enc: mk.enc, key: key.ref, val: val.ref }
	m.buckets[mk.hash] = bucket
	m.size++
	m.mod_count++
	return null_value()
}

fn (mut vm Vm) jmap_remove(mut ts &ThreadState, mut m &JavaMap, key JavaValue) !JavaValue {
	mk := vm.map_key_encode(mut ts, key)!
	mut bucket := m.buckets[mk.hash] or { return null_value() }
	for i, e in bucket {
		if (mk.enc.len > 0 && e.key_enc == mk.enc) || (mk.enc.len == 0 && vm.map_key_eq(mut ts, mk, key, e)!) {
			old := e.val
			bucket.delete(i)
			m.buckets[mk.hash] = bucket
			m.size--
			m.mod_count++
			return reference_value(old)
		}
	}
	return null_value()
}

fn (mut vm Vm) jmap_of(r ObjectRef) !&JavaMap {
	mut o := vm.heap(r)!
	if o.jmap != none {
		return o.jmap or { return VmError{ kind: .runtime, message: 'bad map state', offset: -1 } }
	}
	m := &JavaMap{ buckets: map[i64][]MapEntry{} }
	o.jmap = m
	return m
}

fn (mut vm Vm) jlist_of(r ObjectRef) ![]JavaValue {
	mut o := vm.heap(r)!
	if o.jlist != none {
		return o.jlist or { []JavaValue{} }
	}
	o.jlist = []JavaValue{}
	return o.jlist or { []JavaValue{} }
}

// --------------------------------------------------------------------------
// Registration
// --------------------------------------------------------------------------

pub fn (mut vm Vm) register_builtins_collections() ! {
	vm.add_synth('java/util/HashMap$Node', 'java/lang/Object', [
		SynthField{ name: 'key', desc: 'Ljava/lang/Object;' },
		SynthField{ name: 'value', desc: 'Ljava/lang/Object;' },
	])
	vm.add_synth('java/util/ArrayList$Itr', 'java/lang/Object', [])
	vm.add_synth('java/util/HashSet$Itr', 'java/lang/Object', [])
	vm.add_synth('java/util/HashMap$ValueItr', 'java/lang/Object', [])
	vm.add_synth('java/util/HashMap$KeyItr', 'java/lang/Object', [])
	vm.register_objects_natives()
	vm.register_arraylist_natives()
	vm.register_hashmap_natives()
	vm.register_hashset_natives()
	vm.register_iterator_natives()
	vm.register_arrays_natives()!
	vm.register_collections_natives()!
}

// add_synth registers extra synthesized classes at runtime (collections).
pub struct SynthField {
	name string
	desc string
}

// add_synth registers an extra synthesized JDK class at runtime.
pub fn (mut vm Vm) add_synth(name string, super_c string, fields []SynthField) {
	if name in vm.inner.synth_classes {
		return
	}
	vm.inner.synth_classes[name] = super_c
	vm.inner.synth_fields[name] = fields
}

fn (mut vm Vm) register_objects_natives() {
	vm.reg('java/util/Objects', 'requireNonNull', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'requireNonNull')
		}
		return args[0]
	})
	vm.reg('java/util/Objects', 'requireNonNull', '(Ljava/lang/Object;Ljava/lang/String;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			msg := vm.string_of_ref(args[1].ref) or { 'requireNonNull' }
			return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', msg)
		}
		return args[0]
	})
	vm.reg('java/util/Objects', 'equals', '(Ljava/lang/Object;Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(vm.component_equals('Ljava/lang/Object;', args[0], args[1], mut ctx.thread)!)
	})
	vm.reg('java/util/Objects', 'hashCode', '(Ljava/lang/Object;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		h := vm.java_hash_value('Ljava/lang/Object;', args[0], mut ctx.thread)!
		return int_value_i64(jint(h))
	})
	vm.reg('java/util/Objects', 'isNull', '(Ljava/lang/Object;)Z', fn (mut _vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(is_null(args[0]))
	})
	vm.reg('java/util/Objects', 'nonNull', '(Ljava/lang/Object;)Z', fn (mut _vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(!is_null(args[0]))
	})
	vm.reg('java/util/Objects', 'toString', '(Ljava/lang/Object;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return vm.new_java_string_pub(string_to_units('null'))!
		}
		s := vm.java_tostring_value(args[0].ref, mut ctx.thread)!
		return vm.new_java_string_pub(string_to_units(s))!
	})
	vm.reg('java/util/Objects', 'checkIndex', '(II)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if args[0].i < 0 || args[0].i >= args[1].i {
			return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'index ${args[0].i} out of bounds for length ${args[1].i}')
		}
		return int_value_i64(args[0].i)
	})
}

fn (mut vm Vm) new_java_string_pub(units []u16) !JavaValue {
	return reference_value(vm.alloc_string_uninterned(units)!)
}

// --------------------------------------------------------------------------
// ArrayList
// --------------------------------------------------------------------------

fn (mut vm Vm) register_arraylist_natives() {
	vm.reg('java/util/ArrayList', '<init>', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.jlist = []JavaValue{}
		return void_value()
	})
	vm.reg('java/util/ArrayList', '<init>', '(I)V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.jlist = []JavaValue{}
		return void_value()
	})
	vm.reg('java/util/ArrayList', '<init>', '(Ljava/util/Collection;)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		mut items := []JavaValue{}
		if !is_null(args[0]) {
			src := vm.jlist_of(args[0].ref) or { []JavaValue{} }
			for v in src {
				items << v
			}
		}
		o.jlist = items
		return void_value()
	})
	vm.reg('java/util/ArrayList', 'size', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		return int_value(l.len)
	})
	vm.reg('java/util/ArrayList', 'isEmpty', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		return bool_value(l.len == 0)
	})
	vm.reg('java/util/ArrayList', 'add', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		// jlist_of returns a copy-on-access view? no: it returns the slice
		// header; appending through vm helper keeps heap state consistent
		vm.jlist_append(ctx.receiver, args[0])!
		_ = l
		return bool_value(true)
	})
	vm.reg('java/util/ArrayList', 'get', '(I)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		i := int(args[0].i)
		if i < 0 || i >= l.len {
			return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'Index ${i} out of bounds for length ${l.len}')
		}
		return l[i]
	})
	vm.reg('java/util/ArrayList', 'set', '(ILjava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		i := int(args[0].i)
		if i < 0 || i >= l.len {
			return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'Index ${i} out of bounds for length ${l.len}')
		}
		old := l[i]
		vm.jlist_set(ctx.receiver, i, args[1])!
		return old
	})
	vm.reg('java/util/ArrayList', 'remove', '(I)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		i := int(args[0].i)
		if i < 0 || i >= l.len {
			return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'Index ${i} out of bounds for length ${l.len}')
		}
		old := l[i]
		vm.jlist_remove_at(ctx.receiver, i)!
		return old
	})
	vm.reg('java/util/ArrayList', 'remove', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		for i, v in l {
			if vm.component_equals('Ljava/lang/Object;', args[0], v, mut ctx.thread)! {
				vm.jlist_remove_at(ctx.receiver, i)!
				return bool_value(true)
			}
		}
		return bool_value(false)
	})
	vm.reg('java/util/ArrayList', 'contains', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		for v in l {
			if vm.component_equals('Ljava/lang/Object;', args[0], v, mut ctx.thread)! {
				return bool_value(true)
			}
		}
		return bool_value(false)
	})
	vm.reg('java/util/ArrayList', 'clear', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		vm.jlist_clear(ctx.receiver)!
		return void_value()
	})
	vm.reg('java/util/ArrayList', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		s := vm.list_to_string(ctx.receiver, mut ctx.thread)!
		return vm.new_java_string_pub(string_to_units(s))!
	})
	vm.reg('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return vm.new_list_iterator(ctx.receiver)!
	})
	vm.reg('java/util/ArrayList', 'isEmpty2', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		l := vm.jlist_of(ctx.receiver)!
		return bool_value(l.len == 0)
	})
}

fn (mut vm Vm) jlist_append(r ObjectRef, v JavaValue) ! {
	mut o := vm.heap(r)!
	mut l := o.jlist or { []JavaValue{} }
	l << v
	o.jlist = l
}

fn (mut vm Vm) jlist_set(r ObjectRef, i int, v JavaValue) ! {
	mut o := vm.heap(r)!
	mut l := o.jlist or { []JavaValue{} }
	if i < 0 || i >= l.len {
		return VmError{ kind: .runtime, message: 'list set out of bounds', offset: -1 }
	}
	l[i] = v
	o.jlist = l
}

fn (mut vm Vm) jlist_remove_at(r ObjectRef, i int) ! {
	mut o := vm.heap(r)!
	mut l := o.jlist or { []JavaValue{} }
	if i < 0 || i >= l.len {
		return VmError{ kind: .runtime, message: 'list remove out of bounds', offset: -1 }
	}
	l.delete(i)
	o.jlist = l
}

fn (mut vm Vm) jlist_clear(r ObjectRef) ! {
	mut o := vm.heap(r)!
	o.jlist = []JavaValue{}
}

fn (mut vm Vm) list_to_string(r ObjectRef, mut ts &ThreadState) !string {
	l := vm.jlist_of(r)!
	mut out := []u16{}
	out << u16(`[`)
	for i, v in l {
		if i > 0 {
			out << string_to_units(', ')
		}
		if is_null(v) {
			out << string_to_units('null')
		} else {
			o := vm.heap(v.ref)!
			if o.kind == .string {
				out << o.units
			} else {
				out << string_to_units(vm.java_tostring_value(v.ref, mut ts)!)
			}
		}
	}
	out << u16(`]`)
	return units_to_string(out)
}

fn (mut vm Vm) new_list_iterator(target ObjectRef) !JavaValue {
	ref := vm.alloc_instance('java/util/ArrayList$Itr', 0)!
	mut o := vm.heap(ref)!
	o.jiter = IterState{ kind: .list, target: target, index: 0, mod_count: 0 }
	return reference_value(ref)
}

// --------------------------------------------------------------------------
// HashMap
// --------------------------------------------------------------------------

fn (mut vm Vm) register_hashmap_natives() {
	vm.reg('java/util/HashMap', '<init>', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.jmap = &JavaMap{ buckets: map[i64][]MapEntry{} }
		return void_value()
	})
	vm.reg('java/util/HashMap', 'size', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		return int_value(m.size)
	})
	vm.reg('java/util/HashMap', 'isEmpty', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		return bool_value(m.size == 0)
	})
	vm.reg('java/util/HashMap', 'put', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut m := vm.jmap_of(ctx.receiver)!
		return vm.jmap_put(mut ctx.thread, mut m, args[0], args[1]) or { return err }
	})
	vm.reg('java/util/HashMap', 'get', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
		if r.found {
			return reference_value(r.entry.val)
		}
		return null_value()
	})
	vm.reg('java/util/HashMap', 'getOrDefault', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
		if r.found {
			return reference_value(r.entry.val)
		}
		return args[1]
	})
	vm.reg('java/util/HashMap', 'containsKey', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
		return bool_value(r.found)
	})
	vm.reg('java/util/HashMap', 'remove', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut m := vm.jmap_of(ctx.receiver)!
		return vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
	})
	vm.reg('java/util/HashMap', 'clear', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.jmap = &JavaMap{ buckets: map[i64][]MapEntry{} }
		return void_value()
	})
	vm.reg('java/util/HashMap', 'keySet', '()Ljava/util/Set;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		set_ref := vm.alloc_instance('java/util/HashSet', 0)!
		mut so := vm.heap(set_ref)!
		mut inner := &JavaMap{ buckets: map[i64][]MapEntry{} }
		for _, bucket in m.buckets {
			for e in bucket {
				_ = vm.jmap_put(mut ctx.thread, mut inner, reference_value(e.key), reference_value(e.key)) or { continue }
			}
		}
		so.jmap = inner
		return reference_value(set_ref)
	})
	vm.reg('java/util/HashMap', 'values', '()Ljava/util/Collection;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
		mut lo := vm.heap(list_ref)!
		mut vals := []JavaValue{}
		for _, bucket in m.buckets {
			for e in bucket {
				vals << reference_value(e.val)
			}
		}
		lo.jlist = vals
		return reference_value(list_ref)
	})
	vm.reg('java/util/HashMap', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		mut out := []u16{}
		out << u16(`{`)
		mut first := true
		for _, bucket in m.buckets {
			for e in bucket {
				if !first {
					out << string_to_units(', ')
				}
				first = false
				kv := reference_value(e.key)
				if is_null(kv) {
					out << string_to_units('null')
				} else {
					ko := vm.heap(e.key)!
					if ko.kind == .string {
						out << ko.units
					} else {
						out << string_to_units(vm.java_tostring_value(e.key, mut ctx.thread)!)
					}
				}
				out << u16(`=`)
				vo := vm.heap(e.val) or { continue }
				if vo.kind == .string {
					out << vo.units
				} else if vo.kind == .instance && vm.jlist_has(e.val) {
					out << string_to_units(vm.list_to_string(e.val, mut ctx.thread)!)
				} else {
					out << string_to_units(vm.java_tostring_value(e.val, mut ctx.thread)!)
				}
			}
		}
		out << u16(`}`)
		return vm.new_java_string_pub(out)!
	})
	vm.reg('java/util/HashMap', 'entrySet', '()Ljava/util/Set;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
		mut lo := vm.heap(list_ref)!
		mut entries := []JavaValue{}
		for _, bucket in m.buckets {
			for e in bucket {
				nref := vm.alloc_instance('java/util/HashMap$Node', 2)!
				mut no := vm.heap(nref)!
				no.slots[0] = reference_value(e.key)
				no.slots[1] = reference_value(e.val)
				entries << reference_value(nref)
			}
		}
		lo.jlist = entries
		return reference_value(list_ref)
	})
	// HashMap$Node entry accessors
	vm.reg('java/util/HashMap$Node', 'getKey', '()Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		return o.slots[0]
	})
	vm.reg('java/util/HashMap$Node', 'getValue', '()Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		return o.slots[1]
	})
	vm.reg('java/util/HashMap$Node', 'setValue', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		old := o.slots[1]
		o.slots[1] = args[0]
		return old
	})
}

fn (mut vm Vm) jlist_has(r ObjectRef) bool {
	o := vm.heap(r) or { return false }
	return o.jlist != none
}

// --------------------------------------------------------------------------
// HashSet (delegates to its own JavaMap with key==value entries)
// --------------------------------------------------------------------------

fn (mut vm Vm) register_hashset_natives() {
	vm.reg('java/util/HashSet', '<init>', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.jmap = &JavaMap{ buckets: map[i64][]MapEntry{} }
		return void_value()
	})
	vm.reg('java/util/HashSet', 'add', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut m := vm.jmap_of(ctx.receiver)!
		old := vm.jmap_put(mut ctx.thread, mut m, args[0], args[0]) or { return err }
		return bool_value(is_null(old))
	})
	vm.reg('java/util/HashSet', 'contains', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
		return bool_value(r.found)
	})
	vm.reg('java/util/HashSet', 'remove', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut m := vm.jmap_of(ctx.receiver)!
		old := vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
		return bool_value(!is_null(old))
	})
	vm.reg('java/util/HashSet', 'size', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		return int_value(m.size)
	})
	vm.reg('java/util/HashSet', 'isEmpty', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		return bool_value(m.size == 0)
	})
	vm.reg('java/util/HashSet', 'clear', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.jmap = &JavaMap{ buckets: map[i64][]MapEntry{} }
		return void_value()
	})
	vm.reg('java/util/HashSet', 'iterator', '()Ljava/util/Iterator;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		_ = vm.jmap_of(ctx.receiver)!
		ref := vm.alloc_instance('java/util/HashSet$Itr', 0)!
		mut o := vm.heap(ref)!
		o.jiter = IterState{ kind: .map_keys, target: ctx.receiver, index: 0, mod_count: 0 }
		return reference_value(ref)
	})
	vm.reg('java/util/HashSet', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		m := vm.jmap_of(ctx.receiver)!
		mut out := []u16{}
		out << u16(`[`)
		mut first := true
		for _, bucket in m.buckets {
			for e in bucket {
				if !first {
					out << string_to_units(', ')
				}
				first = false
				ko := vm.heap(e.key) or { continue }
				if ko.kind == .string {
					out << ko.units
				} else {
					out << string_to_units(vm.java_tostring_value(e.key, mut ctx.thread)!)
				}
			}
		}
		out << u16(`]`)
		return vm.new_java_string_pub(out)!
	})
}

// --------------------------------------------------------------------------
// Iterator (ArrayList$Itr, HashSet$Itr, HashMap value iterators)
// --------------------------------------------------------------------------

fn (mut vm Vm) register_iterator_natives() {
	for cls in ['java/util/ArrayList$Itr', 'java/util/HashSet$Itr', 'java/util/HashMap$ValueItr',
		'java/util/HashMap$KeyItr'] {
		c := cls
		vm.reg(c, 'hasNext', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			mut st := vm.iter_state(ctx.receiver)!
			h := vm.iter_has_next(mut st) or { false }
			return bool_value(h)
		})
		vm.reg(c, 'next', '()Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			return vm.iter_next(ctx.receiver, mut ctx.thread) or { return err }
		})
	}
	// HashMap values()/keySet().iterator() create proper iterators
	vm.reg('java/util/HashMap', 'newValueItr', '()Ljava/util/Iterator;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		ref := vm.alloc_instance('java/util/HashMap$ValueItr', 0)!
		mut o := vm.heap(ref)!
		o.jiter = IterState{ kind: .map_values, target: ctx.receiver, index: 0, mod_count: 0 }
		return reference_value(ref)
	})
}

fn (mut vm Vm) iter_state(r ObjectRef) !IterState {
	o := vm.heap(r)!
	return o.jiter or { VmError{ kind: .runtime, message: 'iterator state missing', offset: -1 } }
}

fn (mut vm Vm) iter_has_next(mut st IterState) !bool {
	match st.kind {
		.list {
			l := vm.jlist_of(st.target)!
			return st.index < l.len
		}
		.map_keys, .map_values {
			m := vm.jmap_of(st.target)!
			return st.index < m.size
		}
		.map_entries {
			m := vm.jmap_of(st.target)!
			return st.index < m.size
		}
	}
}

fn (mut vm Vm) iter_next(r ObjectRef, mut ts &ThreadState) !JavaValue {
	mut o := vm.heap(r)!
	mut st := o.jiter or {
		return VmError{ kind: .runtime, message: 'iterator state missing', offset: -1 }
	}
	match st.kind {
		.list {
			l := vm.jlist_of(st.target)!
			if st.index >= l.len {
				return vm.throw_java(mut ts, 'java/util/NoSuchElementException', 'iterator exhausted')
			}
			v := l[st.index]
			st.index++
			o.jiter = st
			return v
		}
		else {
			m := vm.jmap_of(st.target)!
			// walk buckets in order
			mut seen := 0
			for _, bucket in m.buckets {
				for e in bucket {
					if seen == st.index {
						st.index++
						o.jiter = st
						return match st.kind {
							.map_keys { reference_value(e.key) }
							.map_values { reference_value(e.val) }
							else { reference_value(e.key) }
						}
					}
					seen++
				}
			}
			return vm.throw_java(mut ts, 'java/util/NoSuchElementException', 'iterator exhausted')
		}
	}
}

// --------------------------------------------------------------------------
// Arrays
// --------------------------------------------------------------------------

fn (mut vm Vm) register_arrays_natives() ! {
	// Arrays.toString overloads
	descs := ['([I)', '([J)', '([Z)', '([C)', '([F)', '([D)', '([B)', '([S)', '([Ljava/lang/Object;)']
	for d in descs {
		dd := d
		vm.reg('java/util/Arrays', 'toString', '${dd}Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			if is_null(args[0]) {
				return vm.new_java_string_pub(string_to_units('null'))!
			}
			s := vm.array_contents_to_string(args[0].ref, mut ctx.thread)!
			return vm.new_java_string_pub(string_to_units(s))!
		})
	}
	// primitive sorts (insertion sort — fine for v1 workloads)
	sorters := [
		SorterSpec{ desc: '([I)', kind: SorterKind.ints },
		SorterSpec{ desc: '([J)', kind: SorterKind.longs },
		SorterSpec{ desc: '([D)', kind: SorterKind.doubles },
	]
	for sd in sorters {
		sk := sd.kind
		dd := sd.desc
		vm.reg('java/util/Arrays', 'sort', dd, fn [sk] (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			mut o := vm.heap(args[0].ref)!
			vm.sort_java_value_array(mut o.arr, sk)!
			return void_value()
		})
	}
	vm.reg('java/util/Arrays', 'fill', '([II)V', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(args[0].ref)!
		for i in 0 .. o.arr.len {
			o.arr[i] = args[1]
		}
		return void_value()
	})
	// Arrays.asList — backed by an ArrayList over the array contents
	// (deviation: add/remove succeed where real Java throws
	// UnsupportedOperationException)
	vm.reg('java/util/Arrays', 'asList', '([Ljava/lang/Object;)Ljava/util/List;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
		mut lo := vm.heap(list_ref)!
		mut items := []JavaValue{}
		if !is_null(args[0]) {
			ao := vm.heap(args[0].ref)!
			for v in ao.arr {
				items << v
			}
		}
		lo.jlist = items
		return reference_value(list_ref)
	})
}

struct SorterSpec {
	desc string
	kind SorterKind
}

enum SorterKind {
	ints
	longs
	doubles
}

fn (mut vm Vm) sort_java_value_array(mut arr []JavaValue, kind SorterKind) ! {
	// insertion sort (stable, simple)
	for i := 1; i < arr.len; i++ {
		mut j := i
		for j > 0 && vm.sort_less(arr[j], arr[j - 1], kind)! {
			arr[j], arr[j - 1] = arr[j - 1], arr[j]
			j--
		}
	}
}

fn (mut vm Vm) sort_less(a JavaValue, b JavaValue, kind SorterKind) !bool {
	match kind {
		.ints { return a.i < b.i }
		.longs { return a.i < b.i }
		.doubles {
			return math_f64_lt(a.f, b.f)
		}
	}
}

fn math_f64_lt(a f64, b f64) bool {
	return a < b
}

fn (mut vm Vm) array_contents_to_string(r ObjectRef, mut ts &ThreadState) !string {
	o := vm.heap(r)!
	mut out := []u16{}
	out << u16(`[`)
	for i, v in o.arr {
		if i > 0 {
			out << string_to_units(', ')
		}
		if o.elem_kind == .reference {
			if is_null(v) {
				out << string_to_units('null')
			} else {
				eo := vm.heap(v.ref)!
				if eo.kind == .string {
					out << eo.units
				} else {
					out << string_to_units(vm.java_tostring_value(v.ref, mut ts)!)
				}
			}
		} else {
			out << string_to_units(wrapper_value_string(o.elem_desc, v))
		}
	}
	out << u16(`]`)
	return units_to_string(out)
}

// --------------------------------------------------------------------------
// Collections
// --------------------------------------------------------------------------

// vm_list_of_impl backs List.of: accepts either a single Object[] argument
// (the varargs array form) or the fixed-arity element forms.
fn vm_list_of_impl(mut vm Vm, args []JavaValue) !JavaValue {
	list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
	mut lo := vm.heap(list_ref)!
	mut items := []JavaValue{}
	if args.len == 1 && args[0].kind == .reference && !is_null(args[0]) {
		ao := vm.heap(args[0].ref)!
		if ao.kind == .array {
			for v in ao.arr {
				items << v
			}
		} else {
			items << args[0]
		}
	} else {
		for v in args {
			items << v
		}
	}
	lo.jlist = items
	return reference_value(list_ref)
}

fn (mut vm Vm) register_collections_natives() ! {
	vm.reg('java/util/List', 'of', '([Ljava/lang/Object;)Ljava/util/List;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm_list_of_impl(mut vm, args)
	})
	// fixed-arity overloads of(E)/of(E,E)/... (javac picks these for <= 10 args)
	for n := 0; n <= 10; n++ {
		mut d := '('
		for _ in 0 .. n {
			d += 'Ljava/lang/Object;'
		}
		d += ')Ljava/util/List;'
		dd := d
		vm.reg('java/util/List', 'of', dd, fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return vm_list_of_impl(mut vm, args)
		})
	}
	vm.reg('java/util/Collections', 'reverse', '(Ljava/util/List;)V', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(args[0].ref)!
		l := o.jlist or { []JavaValue{} }
		mut rev := []JavaValue{cap: l.len}
		for i := l.len - 1; i >= 0; i-- {
			rev << l[i]
		}
		o.jlist = rev
		return void_value()
	})
	vm.reg('java/util/Collections', 'shuffle', '(Ljava/util/List;)V', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(args[0].ref)!
		mut l := o.jlist or { []JavaValue{} }
		// deterministic shuffle using xorshift on rand_state
		for i := l.len - 1; i > 0; i-- {
			vm.inner.rand_state ^= vm.inner.rand_state << 13
			vm.inner.rand_state ^= vm.inner.rand_state >> 7
			vm.inner.rand_state ^= vm.inner.rand_state << 17
			j := int(vm.inner.rand_state % u64(i + 1))
			l[i], l[j] = l[j], l[i]
		}
		o.jlist = l
		return void_value()
	})
	vm.reg('java/util/Collections', 'sort', '(Ljava/util/List;)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		vm.collections_sort(args[0].ref, 0, mut ctx.thread)!
		return void_value()
	})
	vm.reg('java/util/Collections', 'sort', '(Ljava/util/List;Ljava/util/Comparator;)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		vm.collections_sort(args[0].ref, args[1].ref.id, mut ctx.thread)!
		return void_value()
	})
}

// collections_sort sorts an ArrayList in place using compareTo or a
// Comparator instance (comparator id 0 = natural order).
fn (mut vm Vm) collections_sort(list_ref ObjectRef, comparator_id u64, mut ts &ThreadState) ! {
	mut o := vm.heap(list_ref)!
	l := o.jlist or { []JavaValue{} }
	// merge sort for stability
	if l.len <= 1 {
		return
	}
	mut sorted := vm.merge_sort_values(l.clone(), comparator_id, mut ts)!
	o.jlist = sorted
}

fn (mut vm Vm) merge_sort_values(arr []JavaValue, comparator_id u64, mut ts &ThreadState) ![]JavaValue {
	if arr.len <= 1 {
		return arr
	}
	mid := arr.len / 2
	left := vm.merge_sort_values(arr[..mid].clone(), comparator_id, mut ts)!
	right := vm.merge_sort_values(arr[mid..].clone(), comparator_id, mut ts)!
	mut out := []JavaValue{cap: arr.len}
	mut i := 0
	mut j := 0
	for i < left.len && j < right.len {
		if vm.values_le(left[i], right[j], comparator_id, mut ts)! {
			out << left[i]
			i++
		} else {
			out << right[j]
			j++
		}
	}
	for i < left.len {
		out << left[i]
		i++
	}
	for j < right.len {
		out << right[j]
		j++
	}
	return out
}

fn (mut vm Vm) values_le(a JavaValue, b JavaValue, comparator_id u64, mut ts &ThreadState) !bool {
	if comparator_id != 0 {
		o := vm.heap_by_id(comparator_id)!
		r := vm.invoke_virtual_dispatch(ObjectRef{ id: comparator_id }, o.class_name, none, 'compare', '(Ljava/lang/Object;Ljava/lang/Object;)I', [
			a,
			b,
		], mut ts)!
		return r.i <= 0
	}
	oa := vm.heap(a.ref)!
	r := vm.invoke_virtual_dispatch(a.ref, oa.class_name, none, 'compareTo', '(Ljava/lang/Object;)I', [b], mut ts)!
	return r.i <= 0
}

fn (mut vm Vm) heap_by_id(id u64) !&HeapObject {
	return vm.heap(ObjectRef{ id: id })
}
