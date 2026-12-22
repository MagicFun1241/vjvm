module core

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
	jmatch     ?&MatcherState
	def_loader u64
}

// Stream state for the lazy java.util.stream pipeline: a source (list ref,
// primitive range, or generator) plus the ordered chain of intermediate
// stages. Terminals drive a single pass; short-circuit terminals stop early.
pub enum StreamKind {
	ref
	int_
	long_
	double_
}

pub enum StageKind {
	filter
	map
	map_to
	flat_map
	distinct
	sorted
	sorted_cmp
	peek
	limit
	skip
	take_while
	drop_while
	boxed
}

pub struct StreamStage {
pub mut:
	kind StageKind
	lam  ObjectRef // callback (lambda/Comparator); none for limit/skip
	a    i64
	b    i64
}

pub enum StreamSrcKind {
	list
	range
	range_closed
	iterate
	generate
	empty
}

pub struct StreamData {
pub mut:
	magic  u64
	kind   StreamKind
	src    StreamSrcKind
	list   []JavaValue // materialized source elements (primitives stay raw)
	seed   JavaValue   // iterate/generate seed
	lam    ObjectRef   // iterate UnaryOperator / generate Supplier
	lo     i64
	hi     i64
	stages []StreamStage
}

// MatcherState backs java.util.regex.Matcher instances: the compiled-pattern
// key, the searched text, the current match and the find() scan position.
pub struct MatcherState {
pub mut:
	pat        ObjectRef // the java/util/regex/Pattern instance
	pat_key    string    // '<flags>:<pattern>' regex_cache key
	text       []u16
	start      int
	end        int
	caps       []int
	pos        int
	append_pos int
	valid      bool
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

// class_mirror resolves a class and returns its java/lang/Class mirror ref.
pub fn (mut vm Vm) class_mirror(name string) !ObjectRef {
	if name.starts_with('[') {
		// array classes have no runtime class record — a bare mirror carries
		// the descriptor (getComponentType/getName work off mirror_of)
		return vm.alloc_class_mirror(name)!
	}
	rc := vm.resolve_class_relaxed(name)!
	return rc.mirror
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

pub fn (mut vm Vm) map_key_encode(mut ts &ThreadState, v JavaValue) !MapKey {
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

pub struct MapKey {
pub mut:
	enc  string
	hash i64
}

pub fn (mut vm Vm) map_key_eq(mut ts &ThreadState, a MapKey, ka JavaValue, b MapEntry) !bool {
	if a.enc.len > 0 || b.key_enc.len > 0 {
		return a.enc == b.key_enc
	}
	if ka.ref.id == b.key.id {
		return true
	}
	return vm.component_equals('Ljava/lang/Object;', reference_value(b.key), ka, mut ts)!
}

pub struct MapEntryOpt {
pub mut:
	found bool
	entry MapEntry
}

pub fn (mut vm Vm) jmap_get_entry(mut ts &ThreadState, m &JavaMap, key JavaValue) !MapEntryOpt {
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

pub fn (mut vm Vm) jmap_put(mut ts &ThreadState, mut m &JavaMap, key JavaValue, val JavaValue) !JavaValue {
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

pub fn (mut vm Vm) jmap_remove(mut ts &ThreadState, mut m &JavaMap, key JavaValue) !JavaValue {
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

pub fn (mut vm Vm) jmap_of(r ObjectRef) !&JavaMap {
	mut o := vm.heap(r)!
	if o.jmap != none {
		return o.jmap or { return VmError{ kind: .runtime, message: 'bad map state', offset: -1 } }
	}
	m := &JavaMap{ buckets: map[i64][]MapEntry{} }
	o.jmap = m
	return m
}

pub fn (mut vm Vm) jlist_of(r ObjectRef) ![]JavaValue {
	mut o := vm.heap(r)!
	if o.jlist != none {
		return o.jlist or { []JavaValue{} }
	}
	o.jlist = []JavaValue{}
	return o.jlist or { []JavaValue{} }
}

pub fn (mut vm Vm) jlist_append(r ObjectRef, v JavaValue) ! {
	mut o := vm.heap(r)!
	mut l := o.jlist or { []JavaValue{} }
	l << v
	o.jlist = l
}

pub fn (mut vm Vm) jlist_set(r ObjectRef, i int, v JavaValue) ! {
	mut o := vm.heap(r)!
	mut l := o.jlist or { []JavaValue{} }
	if i < 0 || i >= l.len {
		return VmError{ kind: .runtime, message: 'list set out of bounds', offset: -1 }
	}
	l[i] = v
	o.jlist = l
}

pub fn (mut vm Vm) jlist_remove_at(r ObjectRef, i int) ! {
	mut o := vm.heap(r)!
	mut l := o.jlist or { []JavaValue{} }
	if i < 0 || i >= l.len {
		return VmError{ kind: .runtime, message: 'list remove out of bounds', offset: -1 }
	}
	l.delete(i)
	o.jlist = l
}

pub fn (mut vm Vm) jlist_clear(r ObjectRef) ! {
	mut o := vm.heap(r)!
	o.jlist = []JavaValue{}
}

pub fn (mut vm Vm) new_list_iterator(target ObjectRef) !JavaValue {
	ref := vm.alloc_instance('java/util/ArrayList$Itr', 0)!
	mut o := vm.heap(ref)!
	o.jiter = IterState{ kind: .list, target: target, index: 0, mod_count: 0 }
	return reference_value(ref)
}

pub fn (mut vm Vm) jlist_has(r ObjectRef) bool {
	o := vm.heap(r) or { return false }
	return o.jlist != none
}

pub fn (mut vm Vm) iter_state(r ObjectRef) !IterState {
	o := vm.heap(r)!
	return o.jiter or { VmError{ kind: .runtime, message: 'iterator state missing', offset: -1 } }
}

pub fn (mut vm Vm) iter_has_next(mut st IterState) !bool {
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

pub fn (mut vm Vm) iter_next(r ObjectRef, mut ts &ThreadState) !JavaValue {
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

pub fn (mut vm Vm) heap_by_id(id u64) !&HeapObject {
	return vm.heap(ObjectRef{ id: id })
}

pub fn (mut vm Vm) inst_slot(rc &RuntimeClass, r ObjectRef, key string) !JavaValue {
	o := vm.heap(r)!
	s := rc.field_slot[key] or {
		return VmError{ kind: .runtime, message: 'field ${key} missing on ${rc.name}', offset: -1 }
	}
	return o.slots[s]
}

pub fn (mut vm Vm) set_inst_slot(rc &RuntimeClass, r ObjectRef, key string, v JavaValue) ! {
	mut o := vm.heap(r)!
	s := rc.field_slot[key] or {
		return VmError{ kind: .runtime, message: 'field ${key} missing on ${rc.name}', offset: -1 }
	}
	o.slots[s] = v
}

pub fn (mut vm Vm) new_java_string(units []u16) !JavaValue {
	return reference_value(vm.alloc_string_uninterned(units)!)
}
