module vjvm

// Heap object model. Objects are &HeapObject (stable under the tracing GC)
// stored in a Vm-owned table keyed by id; ObjectRef is the public opaque
// handle. Instance fields use declared slot layouts (one slot per field,
// layout owned by the RuntimeClass), arrays use a uniform JavaValue store,
// strings keep exact UTF-16 code units.

pub enum HeapKind {
	instance
	array
	string
	class_mirror
}

// JavaMap is the V-side state of HashMap/HashSet. Keys with an exact encoding
// (primitives, boxed values, strings) compare by `key_enc`; user-class keys
// compare via Java equals() (key_enc == '') in per-hashCode buckets.
pub struct MapEntry {
pub mut:
	key_enc string
	key     ObjectRef
	val     ObjectRef
}

pub struct JavaMap {
pub mut:
	buckets   map[i64][]MapEntry
	size      int
	mod_count int
}

pub enum IterKind {
	list
	map_keys
	map_values
	map_entries
}

pub struct IterState {
pub mut:
	kind      IterKind
	target    ObjectRef
	index     int
	mod_count int
}

@[heap]
pub struct HeapObject {
pub mut:
	kind       HeapKind
	class_name string
	slots      []JavaValue
	elem_kind  ValueKind
	elem_desc  string
	arr        []JavaValue
	units      []u16
	mirror_of  string
	jlist      ?[]JavaValue
	jmap       ?&JavaMap
	jiter      ?IterState
	trace      ?[]FrameSnapshot
	lambda     ?LambdaData
}

// is_string reports whether this object is a Java string.
pub fn (o &HeapObject) is_string() bool { return o.kind == .string }

// units_key builds a lossless map key from UTF-16 units (2 raw bytes per unit).
pub fn units_key(units []u16) string {
	mut b := []u8{len: units.len * 2}
	for i, u in units {
		b[i * 2] = u8(u)
		b[i * 2 + 1] = u8(u >> 8)
	}
	return b.bytestr()
}

// --------------------------------------------------------------------------
// Vm allocation/lookup helpers (Vm struct is declared in vm.v)
// --------------------------------------------------------------------------

pub fn (mut vm Vm) alloc_instance(class_name string, slot_count int) !ObjectRef {
	if vm.inner.objects.len >= int(vm.inner.config.max_heap_objects) {
		return VmError{ kind: .runtime, message: 'heap object limit exceeded (${vm.inner.config.max_heap_objects})', offset: -1 }
	}
	vm.inner.heap_sync.lock()
	defer {
		vm.inner.heap_sync.unlock()
	}
	id := vm.inner.next_object
	vm.inner.next_object++
	o := &HeapObject{ kind: .instance, class_name: class_name, slots: []JavaValue{len: slot_count, init: zero_value(.int)} }
	vm.inner.objects[id] = o
	return ObjectRef{ id: id }
}

// alloc_array creates a Java array of the given element type and length.
pub fn (mut vm Vm) alloc_array(elem_kind ValueKind, elem_desc string, len int) !ObjectRef {
	if len < 0 {
		return VmError{ kind: .runtime, message: 'negative array size ${len}', offset: -1 }
	}
	if vm.inner.objects.len + 1 >= int(vm.inner.config.max_heap_objects) {
		return VmError{ kind: .runtime, message: 'heap object limit exceeded (${vm.inner.config.max_heap_objects})', offset: -1 }
	}
	vm.inner.heap_sync.lock()
	defer {
		vm.inner.heap_sync.unlock()
	}
	id := vm.inner.next_object
	vm.inner.next_object++
	o := &HeapObject{ kind: .array, class_name: '[${elem_desc}', elem_kind: elem_kind, elem_desc: elem_desc, arr: []JavaValue{len: len, init: zero_value(elem_kind)} }
	vm.inner.objects[id] = o
	return ObjectRef{ id: id }
}

// alloc_string interns a string by exact UTF-16 content (JVMS 5.1).
pub fn (mut vm Vm) alloc_string(units []u16) !ObjectRef {
	return vm.intern_units(units)
}

// alloc_string_uninterned creates a fresh String object (new String(),
// substring, ...) — not interned.
pub fn (mut vm Vm) alloc_string_uninterned(units []u16) !ObjectRef {
	ref := vm.alloc_instance('java/lang/String', 0)!
	mut o := vm.heap(ref)!
	o.kind = .string
	o.units = units.clone()
	return ref
}

// intern_units interns by exact UTF-16 content (JVMS 5.1): equal content ->
// equal reference. Lock order: intern_sync < heap_sync.
pub fn (mut vm Vm) intern_units(units []u16) !ObjectRef {
	key := units_key(units)
	vm.inner.intern_sync.lock()
	defer {
		vm.inner.intern_sync.unlock()
	}
	if r := vm.inner.interned[key] {
		return r
	}
	if vm.inner.objects.len >= int(vm.inner.config.max_heap_objects) {
		return VmError{ kind: .runtime, message: 'heap object limit exceeded', offset: -1 }
	}
	vm.inner.heap_sync.lock()
	id := vm.inner.next_object
	vm.inner.next_object++
	o := &HeapObject{ kind: .string, class_name: 'java/lang/String', units: units.clone() }
	vm.inner.objects[id] = o
	vm.inner.heap_sync.unlock()
	vm.inner.interned[key] = ObjectRef{ id: id }
	return ObjectRef{ id: id }
}

// alloc_class_mirror creates the java/lang/Class instance for a class.
pub fn (mut vm Vm) alloc_class_mirror(class_name string) !ObjectRef {
	vm.inner.heap_sync.lock()
	defer {
		vm.inner.heap_sync.unlock()
	}
	id := vm.inner.next_object
	vm.inner.next_object++
	o := &HeapObject{ kind: .class_mirror, class_name: 'java/lang/Class', mirror_of: class_name }
	vm.inner.objects[id] = o
	return ObjectRef{ id: id }
}

// heap returns the object for a reference, verifying liveness.
@[inline]
pub fn (vm &Vm) heap(r ObjectRef) !&HeapObject {
	if r.id == 0 {
		return VmError{ kind: .runtime, message: 'null reference', offset: -1 }
	}
	vm.inner.heap_sync.rlock()
	defer {
		vm.inner.heap_sync.runlock()
	}
	return vm.inner.objects[r.id] or {
		return VmError{ kind: .runtime, message: 'stale object reference ${r.id}', offset: -1 }
	}
}

// string_of_ref converts a Java string object to a V string.
pub fn (vm &Vm) string_of_ref(r ObjectRef) !string {
	o := vm.heap(r)!
	if o.kind != .string {
		return VmError{ kind: .runtime, message: 'object is not a String (kind ${o.kind}, class ${o.class_name})', offset: -1 }
	}
	return units_to_string(o.units)
}

// string_units returns the UTF-16 units of a Java string object.
pub fn (vm &Vm) string_units(r ObjectRef) ![]u16 {
	o := vm.heap(r)!
	if o.kind != .string {
		return VmError{ kind: .runtime, message: 'object is not a String (kind ${o.kind}, class ${o.class_name})', offset: -1 }
	}
	return o.units
}

// units_of is the kind-agnostic buffer accessor (StringBuilder/StringBuffer).
pub fn (vm &Vm) units_of(r ObjectRef) ![]u16 {
	o := vm.heap(r)!
	return o.units
}

// class_name_of returns the runtime class name of an object.
pub fn (vm &Vm) class_name_of(r ObjectRef) string {
	o := vm.heap(r) or { return '<invalid>' }
	return o.class_name
}
