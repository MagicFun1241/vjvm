module jdk

import vjvm.core

// java.util subset: ArrayList, HashMap, HashSet, iterators, Objects, Arrays,
// Collections. HashMap/HashSet keep V-side state in core.HeapObject.jmap; keys
// use exact encodings for primitives/strings and Java equals()/hashCode() for
// user classes. Iteration order intentionally differs from HotSpot.

// add_synth registers an extra synthesized class at runtime (public API shim
// over the declarative registry).
pub fn add_synth(mut vm core.Vm, name string, super_c string, fields []core.JdkField) {
	mut jfields := []core.JdkField{}
	for f in fields {
		jfields << core.jdk_field(f.name, f.desc)
	}
	vm.register_jdk_class(
		name:    name
		super_c: super_c
		fields:  jfields
	)
}

// Collection shapes: the concrete classes plus the iterator/entry helpers.
fn register_collection_shapes(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/ArrayList'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/List', 'java/lang/Cloneable', 'java/io/Serializable']
	)
	vm.register_jdk_class(
		name:    'java/util/HashMap'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Map']
	)
	vm.register_jdk_class(
		name:    'java/util/HashSet'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Set']
	)
	vm.register_jdk_class(
		name:    'java/util/LinkedHashMap'
		super_c: 'java/util/HashMap'
		ifaces:  ['java/util/Map']
	)
	vm.register_jdk_class(
		name:    'java/util/LinkedHashSet'
		super_c: 'java/util/HashSet'
		ifaces:  ['java/util/Set']
	)
	vm.register_jdk_class(core.jdk_class('java/util/Objects', 'java/lang/Object'))
	vm.register_jdk_class(core.jdk_class('java/util/Arrays', 'java/lang/Object'))
	vm.register_jdk_class(core.jdk_class('java/util/Collections', 'java/lang/Object'))
	vm.register_jdk_class(
		name:    'java/util/HashMap$Node'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('key', 'Ljava/lang/Object;'),
			core.jdk_field('value', 'Ljava/lang/Object;')]
	)
	for itr in ['java/util/ArrayList$Itr', 'java/util/HashSet$Itr', 'java/util/HashMap$ValueItr',
		'java/util/HashMap$KeyItr'] {
		vm.register_jdk_class(core.jdk_class(itr, 'java/lang/Object'))
	}
}

pub fn register_collections(mut vm core.Vm) ! {
	register_collections_fillins(mut vm)
	register_collection_shapes(mut vm)
	register_objects_natives(mut vm)
	register_arraylist_natives(mut vm)
	register_hashmap_natives(mut vm)
	register_hashset_natives(mut vm)
	register_iterator_natives(mut vm)
	register_arrays_natives(mut vm)!
	register_collections_natives(mut vm)!
}

fn register_objects_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/Objects'
		methods: [
			core.jdk_method('requireNonNull', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'requireNonNull')
				}
				return args[0]
			}),
			core.jdk_method('requireNonNull', '(Ljava/lang/Object;Ljava/lang/String;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					msg := vm.string_of_ref(args[1].ref) or { 'requireNonNull' }
					return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', msg)
				}
				return args[0]
			}),
			core.jdk_method('equals', '(Ljava/lang/Object;Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(vm.component_equals('Ljava/lang/Object;', args[0], args[1], mut ctx.thread)!)
			}),
			core.jdk_method('hashCode', '(Ljava/lang/Object;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				h := vm.java_hash_value('Ljava/lang/Object;', args[0], mut ctx.thread)!
				return core.int_value_i64(core.jint(h))
			}),
			core.jdk_method('isNull', '(Ljava/lang/Object;)Z', fn (mut _vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(core.is_null(args[0]))
			}),
			core.jdk_method('nonNull', '(Ljava/lang/Object;)Z', fn (mut _vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(!core.is_null(args[0]))
			}),
			core.jdk_method('toString', '(Ljava/lang/Object;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return vm.new_java_string(core.string_to_units('null'))!
				}
				s := vm.java_tostring_value(args[0].ref, mut ctx.thread)!
				return vm.new_java_string(core.string_to_units(s))!
			}),
			core.jdk_method('checkIndex', '(II)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 || args[0].i >= args[1].i {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'index ${args[0].i} out of bounds for length ${args[1].i}')
				}
				return core.int_value_i64(args[0].i)
			}),
		]
	)
}

fn register_arraylist_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/ArrayList'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jlist = []core.JavaValue{}
				return core.void_value()
			}),
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jlist = []core.JavaValue{}
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/util/Collection;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut items := []core.JavaValue{}
				if !core.is_null(args[0]) {
					src := vm.jlist_of(args[0].ref) or { []core.JavaValue{} }
					for v in src {
						items << v
					}
				}
				o.jlist = items
				return core.void_value()
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				return core.int_value(l.len)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				return core.bool_value(l.len == 0)
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				// jlist_of returns a copy-on-access view? no: it returns the slice
				// header; appending through vm helper keeps heap state consistent
				vm.jlist_append(ctx.receiver, args[0])!
				_ = l
				return core.bool_value(true)
			}),
			core.jdk_method('get', '(I)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				i := int(args[0].i)
				if i < 0 || i >= l.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'Index ${i} out of bounds for length ${l.len}')
				}
				return l[i]
			}),
			core.jdk_method('set', '(ILjava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				i := int(args[0].i)
				if i < 0 || i >= l.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'Index ${i} out of bounds for length ${l.len}')
				}
				old := l[i]
				vm.jlist_set(ctx.receiver, i, args[1])!
				return old
			}),
			core.jdk_method('remove', '(I)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				i := int(args[0].i)
				if i < 0 || i >= l.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'Index ${i} out of bounds for length ${l.len}')
				}
				old := l[i]
				vm.jlist_remove_at(ctx.receiver, i)!
				return old
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				for i, v in l {
					if vm.component_equals('Ljava/lang/Object;', args[0], v, mut ctx.thread)! {
						vm.jlist_remove_at(ctx.receiver, i)!
						return core.bool_value(true)
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				for v in l {
					if vm.component_equals('Ljava/lang/Object;', args[0], v, mut ctx.thread)! {
						return core.bool_value(true)
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.jlist_clear(ctx.receiver)!
				return core.void_value()
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				s := list_to_string(mut vm, ctx.receiver, mut ctx.thread)!
				return vm.new_java_string(core.string_to_units(s))!
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.new_list_iterator(ctx.receiver)!
			}),
			core.jdk_method('isEmpty2', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				l := vm.jlist_of(ctx.receiver)!
				return core.bool_value(l.len == 0)
			}),
		]
	)
}

fn list_to_string(mut vm core.Vm, r core.ObjectRef, mut ts &core.ThreadState) !string {
	l := vm.jlist_of(r)!
	mut out := []u16{}
	out << u16(`[`)
	for i, v in l {
		if i > 0 {
			out << core.string_to_units(', ')
		}
		if core.is_null(v) {
			out << core.string_to_units('null')
		} else {
			o := vm.heap(v.ref)!
			if o.kind == .string {
				out << o.units
			} else {
				out << core.string_to_units(vm.java_tostring_value(v.ref, mut ts)!)
			}
		}
	}
	out << u16(`]`)
	return core.units_to_string(out)
}

// --------------------------------------------------------------------------
// HashMap
// --------------------------------------------------------------------------

fn register_hashmap_natives(mut vm core.Vm) {
	// HashMap$Node entry accessors
	vm.register_jdk_class(
		name:    'java/util/HashMap'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				return core.void_value()
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				return core.int_value(m.size)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				return core.bool_value(m.size == 0)
			}),
			core.jdk_method('put', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut m := vm.jmap_of(ctx.receiver)!
				return vm.jmap_put(mut ctx.thread, mut m, args[0], args[1]) or { return err }
			}),
			core.jdk_method('get', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if r.found {
					return core.reference_value(r.entry.val)
				}
				return core.null_value()
			}),
			core.jdk_method('getOrDefault', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if r.found {
					return core.reference_value(r.entry.val)
				}
				return args[1]
			}),
			core.jdk_method('containsKey', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				return core.bool_value(r.found)
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut m := vm.jmap_of(ctx.receiver)!
				return vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				return core.void_value()
			}),
			core.jdk_method('keySet', '()Ljava/util/Set;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				set_ref := vm.alloc_instance('java/util/HashSet', 0)!
				mut so := vm.heap(set_ref)!
				mut inner := &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				for _, bucket in m.buckets {
					for e in bucket {
						_ = vm.jmap_put(mut ctx.thread, mut inner, core.reference_value(e.key), core.reference_value(e.key)) or { continue }
					}
				}
				so.jmap = inner
				return core.reference_value(set_ref)
			}),
			core.jdk_method('values', '()Ljava/util/Collection;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
				mut lo := vm.heap(list_ref)!
				mut vals := []core.JavaValue{}
				for _, bucket in m.buckets {
					for e in bucket {
						vals << core.reference_value(e.val)
					}
				}
				lo.jlist = vals
				return core.reference_value(list_ref)
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				mut out := []u16{}
				out << u16(`{`)
				mut first := true
				for _, bucket in m.buckets {
					for e in bucket {
						if !first {
							out << core.string_to_units(', ')
						}
						first = false
						kv := core.reference_value(e.key)
						if core.is_null(kv) {
							out << core.string_to_units('null')
						} else {
							ko := vm.heap(e.key)!
							if ko.kind == .string {
								out << ko.units
							} else {
								out << core.string_to_units(vm.java_tostring_value(e.key, mut ctx.thread)!)
							}
						}
						out << u16(`=`)
						vo := vm.heap(e.val) or { continue }
						if vo.kind == .string {
							out << vo.units
						} else if vo.kind == .instance && vm.jlist_has(e.val) {
							out << core.string_to_units(list_to_string(mut vm, e.val, mut ctx.thread)!)
						} else {
							out << core.string_to_units(vm.java_tostring_value(e.val, mut ctx.thread)!)
						}
					}
				}
				out << u16(`}`)
				return vm.new_java_string(out)!
			}),
			core.jdk_method('entrySet', '()Ljava/util/Set;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
				mut lo := vm.heap(list_ref)!
				mut entries := []core.JavaValue{}
				for _, bucket in m.buckets {
					for e in bucket {
						nref := vm.alloc_instance('java/util/HashMap$Node', 2)!
						mut no := vm.heap(nref)!
						no.slots[0] = core.reference_value(e.key)
						no.slots[1] = core.reference_value(e.val)
						entries << core.reference_value(nref)
					}
				}
				lo.jlist = entries
				return core.reference_value(list_ref)
			}),
		]
	)

	vm.register_jdk_class(
		name:    'java/util/HashMap$Node'
		methods: [
			core.jdk_method('getKey', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				return o.slots[0]
			}),
			core.jdk_method('getValue', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				return o.slots[1]
			}),
			core.jdk_method('setValue', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				old := o.slots[1]
				o.slots[1] = args[0]
				return old
			}),
		]
	)
}

// --------------------------------------------------------------------------
// HashSet (delegates to its own core.JavaMap with key==value entries)
// --------------------------------------------------------------------------

fn register_hashset_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/HashSet'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				return core.void_value()
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut m := vm.jmap_of(ctx.receiver)!
				old := vm.jmap_put(mut ctx.thread, mut m, args[0], args[0]) or { return err }
				return core.bool_value(core.is_null(old))
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				r := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				return core.bool_value(r.found)
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut m := vm.jmap_of(ctx.receiver)!
				old := vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
				return core.bool_value(!core.is_null(old))
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				return core.int_value(m.size)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				return core.bool_value(m.size == 0)
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				return core.void_value()
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.jmap_of(ctx.receiver)!
				ref := vm.alloc_instance('java/util/HashSet$Itr', 0)!
				mut o := vm.heap(ref)!
				o.jiter = core.IterState{ kind: .map_keys, target: ctx.receiver, index: 0, mod_count: 0 }
				return core.reference_value(ref)
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				m := vm.jmap_of(ctx.receiver)!
				mut out := []u16{}
				out << u16(`[`)
				mut first := true
				for _, bucket in m.buckets {
					for e in bucket {
						if !first {
							out << core.string_to_units(', ')
						}
						first = false
						ko := vm.heap(e.key) or { continue }
						if ko.kind == .string {
							out << ko.units
						} else {
							out << core.string_to_units(vm.java_tostring_value(e.key, mut ctx.thread)!)
						}
					}
				}
				out << u16(`]`)
				return vm.new_java_string(out)!
			}),
		]
	)
}

// --------------------------------------------------------------------------
// Iterator (ArrayList$Itr, HashSet$Itr, HashMap value iterators)
// --------------------------------------------------------------------------

fn register_iterator_natives(mut vm core.Vm) {
	for cls in ['java/util/ArrayList$Itr', 'java/util/HashSet$Itr', 'java/util/HashMap$ValueItr',
		'java/util/HashMap$KeyItr'] {
		c := cls
		vm.register_native(c, 'hasNext', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := vm.iter_state(ctx.receiver)!
			h := vm.iter_has_next(mut st) or { false }
			return core.bool_value(h)
		})
		vm.register_native(c, 'next', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return vm.iter_next(ctx.receiver, mut ctx.thread) or { return err }
		})
	}
	// HashMap values()/keySet().iterator() create proper iterators
	vm.register_jdk_class(
		name:    'java/util/HashMap'
		methods: [
			core.jdk_method('newValueItr', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/HashMap$ValueItr', 0)!
				mut o := vm.heap(ref)!
				o.jiter = core.IterState{ kind: .map_values, target: ctx.receiver, index: 0, mod_count: 0 }
				return core.reference_value(ref)
			}),
		]
	)
}

// --------------------------------------------------------------------------
// Arrays
// --------------------------------------------------------------------------

fn register_arrays_natives(mut vm core.Vm) ! {
	// Arrays.toString overloads
	descs := ['([I)', '([J)', '([Z)', '([C)', '([F)', '([D)', '([B)', '([S)', '([Ljava/lang/Object;)']
	for d in descs {
		dd := d
		vm.register_native('java/util/Arrays', 'toString', '${dd}Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return vm.new_java_string(core.string_to_units('null'))!
			}
			s := array_contents_to_string(mut vm, args[0].ref, mut ctx.thread)!
			return vm.new_java_string(core.string_to_units(s))!
		})
	}
	// primitive sorts (insertion sort — fine for v1 workloads)
	sorters := [
		SorterSpec{ desc: '([I)V', kind: SorterKind.ints },
		SorterSpec{ desc: '([J)V', kind: SorterKind.longs },
		SorterSpec{ desc: '([D)V', kind: SorterKind.doubles },
	]
	for sd in sorters {
		sk := sd.kind
		dd := sd.desc
		vm.register_native('java/util/Arrays', 'sort', dd, fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(args[0].ref)!
			sort_java_value_array(mut vm, mut o.arr, sk)!
			return core.void_value()
		})
	}
	// Arrays.asList — backed by an ArrayList over the array contents
	// (deviation: add/remove succeed where real Java throws
	// UnsupportedOperationException)
	vm.register_jdk_class(
		name:    'java/util/Arrays'
		methods: [
			core.jdk_method('fill', '([II)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(args[0].ref)!
				for i in 0 .. o.arr.len {
					o.arr[i] = args[1]
				}
				return core.void_value()
			}),
			core.jdk_method('asList', '([Ljava/lang/Object;)Ljava/util/List;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
				mut lo := vm.heap(list_ref)!
				mut items := []core.JavaValue{}
				if !core.is_null(args[0]) {
					ao := vm.heap(args[0].ref)!
					for v in ao.arr {
						items << v
					}
				}
				lo.jlist = items
				return core.reference_value(list_ref)
			}),
		]
	)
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

fn sort_java_value_array(mut vm core.Vm, mut arr []core.JavaValue, kind SorterKind) ! {
	// insertion sort (stable, simple)
	for i := 1; i < arr.len; i++ {
		mut j := i
		for j > 0 && sort_less(mut vm, arr[j], arr[j - 1], kind)! {
			arr[j], arr[j - 1] = arr[j - 1], arr[j]
			j--
		}
	}
}

fn sort_less(mut vm core.Vm, a core.JavaValue, b core.JavaValue, kind SorterKind) !bool {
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

fn array_contents_to_string(mut vm core.Vm, r core.ObjectRef, mut ts &core.ThreadState) !string {
	o := vm.heap(r)!
	mut out := []u16{}
	out << u16(`[`)
	for i, v in o.arr {
		if i > 0 {
			out << core.string_to_units(', ')
		}
		if o.elem_kind == .reference {
			if core.is_null(v) {
				out << core.string_to_units('null')
			} else {
				eo := vm.heap(v.ref)!
				if eo.kind == .string {
					out << eo.units
				} else {
					out << core.string_to_units(vm.java_tostring_value(v.ref, mut ts)!)
				}
			}
		} else {
			out << core.string_to_units(wrapper_value_string(o.elem_desc, v))
		}
	}
	out << u16(`]`)
	return core.units_to_string(out)
}

// --------------------------------------------------------------------------
// Collections
// --------------------------------------------------------------------------

// vm_list_of_impl backs List.of: accepts either a single Object[] argument
// (the varargs array form) or the fixed-arity element forms.
fn vm_list_of_impl(mut vm core.Vm, args []core.JavaValue) !core.JavaValue {
	list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
	mut lo := vm.heap(list_ref)!
	mut items := []core.JavaValue{}
	if args.len == 1 && args[0].kind == .reference && !core.is_null(args[0]) {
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
	return core.reference_value(list_ref)
}

fn register_collections_natives(mut vm core.Vm) ! {
	// fixed-arity overloads of(E)/of(E,E)/... (javac picks these for <= 10 args)
	vm.register_jdk_class(
		name:    'java/util/List'
		methods: [
			core.jdk_method('of', '([Ljava/lang/Object;)Ljava/util/List;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm_list_of_impl(mut vm, args)
			}),
		]
	)

	for n := 0; n <= 10; n++ {
		mut d := '('
		for _ in 0 .. n {
			d += 'Ljava/lang/Object;'
		}
		d += ')Ljava/util/List;'
		dd := d
		vm.register_native('java/util/List', 'of', dd, fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return vm_list_of_impl(mut vm, args)
		})
	}
	vm.register_jdk_class(
		name:    'java/util/Collections'
		methods: [
			core.jdk_method('reverse', '(Ljava/util/List;)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(args[0].ref)!
				l := o.jlist or { []core.JavaValue{} }
				mut rev := []core.JavaValue{cap: l.len}
				for i := l.len - 1; i >= 0; i-- {
					rev << l[i]
				}
				o.jlist = rev
				return core.void_value()
			}),
			core.jdk_method('shuffle', '(Ljava/util/List;)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(args[0].ref)!
				mut l := o.jlist or { []core.JavaValue{} }
				// deterministic shuffle using xorshift on rand_state
				for i := l.len - 1; i > 0; i-- {
					vm.inner.rand_state ^= vm.inner.rand_state << 13
					vm.inner.rand_state ^= vm.inner.rand_state >> 7
					vm.inner.rand_state ^= vm.inner.rand_state << 17
					j := int(vm.inner.rand_state % u64(i + 1))
					l[i], l[j] = l[j], l[i]
				}
				o.jlist = l
				return core.void_value()
			}),
			core.jdk_method('sort', '(Ljava/util/List;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				collections_sort(mut vm, args[0].ref, 0, mut ctx.thread)!
				return core.void_value()
			}),
			core.jdk_method('sort', '(Ljava/util/List;Ljava/util/Comparator;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				collections_sort(mut vm, args[0].ref, args[1].ref.id, mut ctx.thread)!
				return core.void_value()
			}),
		]
	)
}

// collections_sort sorts an ArrayList in place using compareTo or a
// Comparator instance (comparator id 0 = natural order).
fn collections_sort(mut vm core.Vm, list_ref core.ObjectRef, comparator_id u64, mut ts &core.ThreadState) ! {
	mut o := vm.heap(list_ref)!
	l := o.jlist or { []core.JavaValue{} }
	// merge sort for stability
	if l.len <= 1 {
		return
	}
	mut sorted := merge_sort_values(mut vm, l.clone(), comparator_id, mut ts)!
	o.jlist = sorted
}

fn merge_sort_values(mut vm core.Vm, arr []core.JavaValue, comparator_id u64, mut ts &core.ThreadState) ![]core.JavaValue {
	if arr.len <= 1 {
		return arr
	}
	mid := arr.len / 2
	left := merge_sort_values(mut vm, arr[..mid].clone(), comparator_id, mut ts)!
	right := merge_sort_values(mut vm, arr[mid..].clone(), comparator_id, mut ts)!
	mut out := []core.JavaValue{cap: arr.len}
	mut i := 0
	mut j := 0
	for i < left.len && j < right.len {
		if values_le(mut vm, left[i], right[j], comparator_id, mut ts)! {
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

fn values_le(mut vm core.Vm, a core.JavaValue, b core.JavaValue, comparator_id u64, mut ts &core.ThreadState) !bool {
	if comparator_id != 0 {
		o := vm.heap_by_id(comparator_id)!
		r := vm.invoke_virtual_dispatch(core.ObjectRef{ id: comparator_id }, o.class_name, none, 'compare', '(Ljava/lang/Object;Ljava/lang/Object;)I', [
			a,
			b,
		], mut ts)!
		return r.i <= 0
	}
	oa := vm.heap(a.ref)!
	r := vm.invoke_virtual_dispatch(a.ref, oa.class_name, none, 'compareTo', '(Ljava/lang/Object;)I', [b], mut ts)!
	return r.i <= 0
}

// --------------------------------------------------------------------------
// Arrays/Objects/Collections fill-ins for framework compatibility
// --------------------------------------------------------------------------

struct ArrCopy {
	desc  string
	kind  core.ValueKind
	edesc string
}

fn register_collections_fillins(mut vm core.Vm) {
	// ---- Objects ----
	vm.register_native('java/util/Objects', 'requireNonNullElse', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if !core.is_null(args[0]) {
				return args[0]
			}
			if core.is_null(args[1]) {
				return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'default is null')
			}
			return args[1]
		})
	vm.register_native('java/util/Objects', 'requireNonNullElseGet', '(Ljava/lang/Object;Ljava/util/function/Supplier;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if !core.is_null(args[0]) {
				return args[0]
			}
			mut ts := ctx.thread
			o := vm.heap(args[1].ref)!
			return vm.invoke_virtual_dispatch(args[1].ref, o.class_name, none, 'get', '()Ljava/lang/Object;', [], mut ts)!
		})
	vm.register_native('java/util/Objects', 'toString', '(Ljava/lang/Object;)Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return vm.new_java_string([]u16{})!
			}
			s := vm.java_tostring_value(args[0].ref, mut ctx.thread)!
			return vm.new_java_string(core.string_to_units(s))!
		})
	// ---- Arrays: deep ops ----
	vm.register_native('java/util/Arrays', 'deepEquals', '([Ljava/lang/Object;[Ljava/lang/Object;)Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut ts := ctx.thread
			return core.bool_value(arrays_deep_equals(mut vm, args[0], args[1], mut ts) or { return err })
		})
	vm.register_native('java/util/Arrays', 'deepToString', '([Ljava/lang/Object;)Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return vm.new_java_string(core.string_to_units('null'))!
			}
			mut ts := ctx.thread
			s := arrays_deep_to_string(mut vm, args[0].ref, mut ts) or { return err }
			return vm.new_java_string(core.string_to_units(s))!
		})
	vm.register_native('java/util/Arrays', 'deepHashCode', '([Ljava/lang/Object;)I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return core.int_value(0)
			}
			mut h := i64(1)
			ao := vm.heap(args[0].ref)!
			mut ts := ctx.thread
			for v in ao.arr {
				h = h * 31 + vm.java_hash_value('Ljava/lang/Object;', v, mut ts) or { 0 }
			}
			return core.int_value_i64(core.jint(h))
		})
	// ---- Arrays: copyOf overloads ----
	mut specs := []ArrCopy{}
	specs << ArrCopy{ desc: '([Ljava/lang/Object;I)[Ljava/lang/Object;', kind: core.ValueKind.reference, edesc: 'Ljava/lang/Object;' }
	specs << ArrCopy{ desc: '([I)[I', kind: core.ValueKind.int, edesc: 'I' }
	specs << ArrCopy{ desc: '([J)[J', kind: core.ValueKind.long, edesc: 'J' }
	specs << ArrCopy{ desc: '([D)[D', kind: core.ValueKind.double, edesc: 'D' }
	specs << ArrCopy{ desc: '([F)[F', kind: core.ValueKind.float, edesc: 'F' }
	specs << ArrCopy{ desc: '([S)[S', kind: core.ValueKind.short, edesc: 'S' }
	specs << ArrCopy{ desc: '([B)[B', kind: core.ValueKind.byte, edesc: 'B' }
	specs << ArrCopy{ desc: '([C)[C', kind: core.ValueKind.char, edesc: 'C' }
	for cpd in specs {
		d0 := cpd.desc
		kind := cpd.kind
		edesc := cpd.edesc
		vm.register_native('java/util/Arrays', 'copyOf', d0,
			fn [kind, edesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.null_value()
				}
				n := int(args[1].i)
				if n < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/NegativeArraySizeException', '${n}')
				}
				src := vm.heap(args[0].ref)!
				arr := vm.alloc_array(kind, edesc, n)!
				mut ao := vm.heap(arr)!
				mut keep := n
				if keep > src.arr.len {
					keep = src.arr.len
				}
				for i in 0 .. keep {
					ao.arr[i] = src.arr[i]
				}
				return core.reference_value(arr)
			})
	}
}

// arrays_deep_equals: element-wise deep comparison.
fn arrays_deep_equals(mut vm core.Vm, a core.JavaValue, b core.JavaValue, mut ts &core.ThreadState) !bool {
	a_null := core.is_null(a)
	b_null := core.is_null(b)
	if a_null != b_null {
		return false
	}
	if a_null {
		return true
	}
	ao := vm.heap(a.ref)!
	bo := vm.heap(b.ref)!
	if ao.arr.len != bo.arr.len {
		return false
	}
	for i in 0 .. ao.arr.len {
		va := ao.arr[i]
		vb := bo.arr[i]
		if core.is_null(va) != core.is_null(vb) {
			return false
		}
		if core.is_null(va) {
			continue
		}
		vao := vm.heap(va.ref)!
		vbo := vm.heap(vb.ref)!
		if vao.kind == .array && vbo.kind == .array && vao.elem_kind == .reference && vbo.elem_kind == .reference {
			if !arrays_deep_equals(mut vm, va, vb, mut ts)! {
				return false
			}
			continue
		}
		if !vm.component_equals('Ljava/lang/Object;', va, vb, mut ts)! {
			return false
		}
	}
	return true
}

// arrays_deep_to_string: Java deepToString format.
fn arrays_deep_to_string(mut vm core.Vm, r core.ObjectRef, mut ts &core.ThreadState) !string {
	o := vm.heap(r)!
	if o.arr.len == 0 {
		return '[]'
	}
	mut out := '['
	for i, v in o.arr {
		if i > 0 {
			out += ', '
		}
		if core.is_null(v) {
			out += 'null'
			continue
		}
		vo := vm.heap(v.ref)!
		if vo.kind == .array && vo.elem_kind == .reference {
			out += arrays_deep_to_string(mut vm, v.ref, mut ts) or { return err }
		} else if vo.kind == .array {
			out += '[..]'
		} else {
			out += vm.java_tostring_value(v.ref, mut ts) or { return err }
		}
	}
	out += ']'
	return out
}
