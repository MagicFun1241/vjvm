module core

import sync
import time
import os

// java.util.concurrent side-table state. One entry per Java object id,
// created eagerly by the class <init> native so concurrent access never
// races on creation. Entries carry their own locks; the registry mutex is
// only held for map access, never while blocking.

@[heap]
pub struct CHMState {
pub:
	mu &sync.RwMutex
}

@[heap]
pub struct RLockState {
pub mut:
	mu     &sync.Mutex
	owner  u64
	count  u32
	fair   bool
	queue  &WaitQueue
}

// CondState is a dedicated wait queue for a ReentrantLock Condition —
// deliberately NOT the object monitor (nested lock/await would deadlock on
// monitor reuse).
@[heap]
pub struct CondState {
pub:
	lock_ref ObjectRef
	mu       &sync.Mutex
	queue    &WaitQueue
}

@[heap]
pub struct CDLState {
pub mut:
	mu    &sync.Mutex
	count i64
	queue &WaitQueue
}

pub enum CFStateKind {
	pending
	done
	exc
}

// CFDep is a registered dependent stage: when this CF completes, each dep
// runs its lambda inline on the completing thread and completes `target`.
// kind: 0 apply, 1 accept, 2 compose, 3 thenRun, 4 pipe (target adopts this
// CF's outcome verbatim), 5 whenComplete, 6 handle, 7 exceptionally,
// 8 combo-participate (this dep only records into ComboState `combo` as
// side `slot`; the combo itself completes the target).
@[heap]
pub struct CFDep {
pub:
	target_ref ObjectRef
	lam        ObjectRef
	kind       int
	combo      u64
	slot       int
	src_ref    ObjectRef // the CF this dep is registered on (exc-object lookups)
}

@[heap]
pub struct CFState {
pub mut:
	mu        &sync.Mutex
	kind      CFStateKind
	result    JavaValue
	exc_msg   string
	exc_ref   ObjectRef // the Throwable of an exceptional completion, when known
	cancelled bool
	queue     &WaitQueue
	deps      []CFDep
}

// ComboState tracks a dependent stage that consumes TWO OR MORE sources
// (thenCombine family, either-family, allOf, anyOf). Each source registers a
// kind-8 CFDep carrying the combo id and its slot; the combo fires the
// target when its trigger condition is met.
@[heap]
pub struct ComboPart {
pub mut:
	done bool
	ok   bool
	val  JavaValue
	emsg string
}

@[heap]
pub struct ComboState {
pub mut:
	mu        &sync.Mutex
	kind      int // 0 combine, 1 acceptBoth, 2 runAfterBoth, 3 applyToEither, 4 acceptEither, 5 runAfterEither, 6 allOf, 7 anyOf
	target    ObjectRef
	lam       ObjectRef
	total     int
	remaining int
	fired     bool
	parts     []ComboPart
}

// FTState backs java.util.concurrent.FutureTask (completion state rides on
// the same object's CFState).
@[heap]
pub struct FTState {
pub mut:
	mu       &sync.Mutex
	ran      bool
	callable ObjectRef
	runnable ObjectRef
	value    JavaValue // fixed result for the (Runnable, V) form
}

// --------------------------------------------------------------------------
// WaitQueue: token-based blocking queue so waiters can deregister by token
// (V chans cannot be compared for identity).
// --------------------------------------------------------------------------

@[heap]
pub struct WaitCh {
pub:
	token u64
	ch    chan bool
pub mut:
	dead bool
}

@[heap]
pub struct WaitQueue {
pub mut:
	next  u64
	items []WaitCh
}

pub fn (mut q WaitQueue) enqueue() (chan bool, u64) {
	q.next++
	ch := chan bool{cap: 1}
	q.items << WaitCh{ token: q.next, ch: ch }
	return ch, q.next
}

pub fn (mut q WaitQueue) remove(token u64) {
	for i, it in q.items {
		if it.token == token {
			q.items.delete(i)
			return
		}
	}
}

// wake_first wakes the first live waiter (release handoff); dead entries
// are pruned on the way.
pub fn (mut q WaitQueue) wake_first() {
	for i, it in q.items {
		if it.dead {
			q.items.delete(i)
			continue
		}
		it.ch.try_push(true)
		q.items.delete(i)
		return
	}
}

// has_live reports whether any un-woken waiter is queued (fair-lock gate).
pub fn (q &WaitQueue) has_live() bool {
	for it in q.items {
		if !it.dead {
			return true
		}
	}
	return false
}

pub fn (mut q WaitQueue) wake_all() {
	for mut it in q.items {
		if !it.dead {
			it.ch.try_push(true)
		}
	}
	q.items.clear()
}

pub enum ParkResult {
	wake
	interrupt
	timeout
}

// juc_park polls a woken channel until signalled, interrupted, or past the
// deadline (deadline < 0 = no deadline).
pub fn juc_park(ch chan bool, mut ts &ThreadState, deadline i64) ParkResult {
	for {
		mut v := false
		if ch.try_pop(mut v) == .success {
			return .wake
		}
		if ts.interrupt_flag {
			return .interrupt
		}
		if deadline >= 0 && time.now().unix_milli() >= deadline {
			return .timeout
		}
		time.sleep(1 * time.millisecond)
	}
}

pub fn juc_deadline(timed_ms i64) i64 {
	if timed_ms < 0 {
		return -1
	}
	return time.now().unix_milli() + timed_ms
}

// --------------------------------------------------------------------------
// side-table registries
// --------------------------------------------------------------------------

fn juc_state_lock(mut vm Vm) {
	vm.inner.juc_sync.lock()
}

fn juc_state_unlock(mut vm Vm) {
	vm.inner.juc_sync.unlock()
}

pub fn (mut vm Vm) chm_state_for(r ObjectRef) &CHMState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.chm_states[r.id] {
		return st
	}
	st := &CHMState{ mu: sync.new_rwmutex() }
	vm.inner.chm_states[r.id] = st
	return st
}

pub fn (mut vm Vm) rlock_state_for(r ObjectRef) &RLockState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.rlock_states[r.id] {
		return st
	}
	st := &RLockState{ mu: sync.new_mutex(), queue: &WaitQueue{} }
	vm.inner.rlock_states[r.id] = st
	return st
}

pub fn (mut vm Vm) cond_state_for(r ObjectRef, lock_ref ObjectRef) &CondState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.cond_states[r.id] {
		return st
	}
	st := &CondState{ lock_ref: lock_ref, mu: sync.new_mutex(), queue: &WaitQueue{} }
	vm.inner.cond_states[r.id] = st
	return st
}

pub fn (mut vm Vm) cdl_state_for(r ObjectRef, initial i64) &CDLState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.cdl_states[r.id] {
		return st
	}
	st := &CDLState{ mu: sync.new_mutex(), count: initial, queue: &WaitQueue{} }
	vm.inner.cdl_states[r.id] = st
	return st
}

pub fn (mut vm Vm) combo_state_for(r ObjectRef, kind int, target ObjectRef, lam ObjectRef, total int) &ComboState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.combo_states[r.id] {
		return st
	}
	mut parts := []ComboPart{}
	for _ in 0 .. total {
		parts << ComboPart{ val: null_value() }
	}
	st := &ComboState{ mu: sync.new_mutex(), kind: kind, target: target, lam: lam, total: total, remaining: total, parts: parts }
	vm.inner.combo_states[r.id] = st
	return st
}

pub fn (mut vm Vm) ft_state_for(r ObjectRef) &FTState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.futask_states[r.id] {
		return st
	}
	st := &FTState{ mu: sync.new_mutex(), value: null_value() }
	vm.inner.futask_states[r.id] = st
	return st
}

// juc_next_id hands out combo ids.
pub fn (mut vm Vm) juc_next_id() u64 {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	vm.inner.next_combo_id++
	return vm.inner.next_combo_id
}

pub fn (mut vm Vm) cf_state_for(r ObjectRef) &CFState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.cf_states[r.id] {
		return st
	}
	st := &CFState{ mu: sync.new_mutex(), kind: .pending, result: null_value(), queue: &WaitQueue{} }
	vm.inner.cf_states[r.id] = st
	return st
}

// juc_finish_thread exposes the module-private finish_thread to jdk-level
// async workers.
pub fn (mut vm Vm) juc_finish_thread(tsid u64) {
	vm.finish_thread(tsid)
}

// LBQState backs LinkedBlockingQueue / ArrayBlockingQueue /
// LinkedBlockingDeque: items live in the instance's jlist; putters park when
// full, takers when empty.
@[heap]
pub struct LBQState {
pub mut:
	mu      &sync.Mutex
	cap     i64 // -1 = unbounded
	putters &WaitQueue
	takers  &WaitQueue
}

// SQState is a strict two-party handoff slot (SynchronousQueue). One pending
// producer at a time (extra producers park on `waiters` and retry); the
// producer parks on its own `cur_ch` until a taker consumes (gen-guarded
// retraction makes timeout races safe).
@[heap]
pub struct SQState {
pub mut:
	mu           &sync.Mutex
	put_val      JavaValue
	has_put      bool
	put_gen      u64
	waiting_take bool
	cur_ch       chan bool
	takers       &WaitQueue
	waiters      &WaitQueue
}

// PBQState backs PriorityQueue / PriorityBlockingQueue (heap in jlist).
@[heap]
pub struct PBQState {
pub mut:
	mu    &sync.Mutex
	cmp   u64 // comparator object id; 0 = natural compareTo
	queue &WaitQueue // blocking take on an empty PriorityBlockingQueue
}

pub fn (mut vm Vm) lbq_state_for(r ObjectRef, cap i64) &LBQState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.lbq_states[r.id] {
		return st
	}
	st := &LBQState{ mu: sync.new_mutex(), cap: cap, putters: &WaitQueue{}, takers: &WaitQueue{} }
	vm.inner.lbq_states[r.id] = st
	return st
}

pub fn (mut vm Vm) sq_state_for(r ObjectRef) &SQState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.sq_states[r.id] {
		return st
	}
	st := &SQState{ mu: sync.new_mutex(), put_val: null_value(), cur_ch: chan bool{cap: 1}, takers: &WaitQueue{}, waiters: &WaitQueue{} }
	vm.inner.sq_states[r.id] = st
	return st
}

pub fn (mut vm Vm) pbq_state_for(r ObjectRef, cmp u64) &PBQState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.pbq_states[r.id] {
		return st
	}
	st := &PBQState{ mu: sync.new_mutex(), cmp: cmp, queue: &WaitQueue{} }
	vm.inner.pbq_states[r.id] = st
	return st
}

// TPEState backs ThreadPoolExecutor: pending task refs, on-demand workers,
// termination latching.
@[heap]
pub struct TPEState {
pub mut:
	mu          &sync.Mutex
	pending     []ObjectRef
	core        int
	max         int
	workers     int
	shutdown    bool
	termin      bool
	wqueue      &WaitQueue // workers waiting for work
	term_q      &WaitQueue // awaitTermination waiters
	worker_refs []ObjectRef // java Thread objects of live workers
	factory     ObjectRef
}

pub fn (mut vm Vm) tpe_state_for(r ObjectRef, core_n int, max_n int) &TPEState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.tpe_states[r.id] {
		return st
	}
	st := &TPEState{
		mu:     sync.new_mutex()
		core:   core_n
		max:    max_n
		wqueue: &WaitQueue{}
		term_q: &WaitQueue{}
	}
	vm.inner.tpe_states[r.id] = st
	return st
}

@[heap]
pub struct SEMState {
pub mut:
	mu      &sync.Mutex
	permits i64
	fair    bool
	queue   &WaitQueue
}

@[heap]
pub struct CBState {
pub mut:
	mu         &sync.Mutex
	parties    int
	count      int
	generation u64
	broken     bool
	queue      &WaitQueue
	action     ObjectRef
}

@[heap]
pub struct EXState {
pub mut:
	mu     &sync.Mutex
	gen    u64
	has_a  bool
	has_b  bool
	slot_a JavaValue
	slot_b JavaValue
	queue  &WaitQueue
}

@[heap]
pub struct RRWLState {
pub mut:
	mu         &sync.Mutex
	w_owner    u64
	w_count    u32
	readers    map[u64]u32
	queue      &WaitQueue
	read_view  ObjectRef
	write_view ObjectRef
}

// RWView marks a ReadLock/WriteLock view object.
@[heap]
pub struct RWView {
pub:
	lock_ref ObjectRef
	write    bool
}

pub fn (mut vm Vm) sem_state_for(r ObjectRef, permits i64, fair bool) &SEMState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.sem_states[r.id] {
		return st
	}
	st := &SEMState{ mu: sync.new_mutex(), permits: permits, fair: fair, queue: &WaitQueue{} }
	vm.inner.sem_states[r.id] = st
	return st
}

pub fn (mut vm Vm) cb_state_for(r ObjectRef, parties int, action ObjectRef) &CBState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.cb_states[r.id] {
		return st
	}
	st := &CBState{ mu: sync.new_mutex(), parties: parties, action: action, queue: &WaitQueue{} }
	vm.inner.cb_states[r.id] = st
	return st
}

pub fn (mut vm Vm) ex_state_for(r ObjectRef) &EXState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.ex_states[r.id] {
		return st
	}
	st := &EXState{ mu: sync.new_mutex(), slot_a: null_value(), slot_b: null_value(), queue: &WaitQueue{} }
	vm.inner.ex_states[r.id] = st
	return st
}

pub fn (mut vm Vm) rrwl_state_for(r ObjectRef) &RRWLState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.rrwl_states[r.id] {
		return st
	}
	st := &RRWLState{ mu: sync.new_mutex(), readers: map[u64]u32{}, queue: &WaitQueue{}, read_view: null_ref, write_view: null_ref }
	vm.inner.rrwl_states[r.id] = st
	return st
}

pub fn (mut vm Vm) rw_view_for(r ObjectRef, lock_ref ObjectRef, write bool) &RWView {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.rw_views[r.id] {
		return st
	}
	st := &RWView{ lock_ref: lock_ref, write: write }
	vm.inner.rw_views[r.id] = st
	return st
}

// COWState guards a CopyOnWriteArrayList/Set's jlist (mutations swap the
// slice; reads are lock-free snapshots).
@[heap]
pub struct COWState {
pub mut:
	mu &sync.Mutex
}

// ADDState is a single-cell adder (LongAdder/DoubleAdder/Accumulator family).
@[heap]
pub struct ADDState {
pub mut:
	mu        &sync.Mutex
	ival      i64
	dval      f64
	lam       ObjectRef // accumulator operator
	identity  JavaValue
}

// UPDState describes an atomic field updater (target class + field key).
@[heap]
pub struct UPDState {
pub mut:
	mu     &sync.Mutex
	cls    string
	key    string
	vdesc  string
}

pub fn (mut vm Vm) cow_state_for(r ObjectRef) &COWState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.cow_states[r.id] {
		return st
	}
	st := &COWState{ mu: sync.new_mutex() }
	vm.inner.cow_states[r.id] = st
	return st
}

pub fn (mut vm Vm) add_state_for(r ObjectRef, ival i64, dval f64, lam ObjectRef, identity JavaValue) &ADDState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.add_states[r.id] {
		return st
	}
	st := &ADDState{ mu: sync.new_mutex(), ival: ival, dval: dval, lam: lam, identity: identity }
	vm.inner.add_states[r.id] = st
	return st
}

pub fn (mut vm Vm) upd_state_for(r ObjectRef, cls string, key string, vdesc string) &UPDState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.upd_states[r.id] {
		return st
	}
	st := &UPDState{ mu: sync.new_mutex(), cls: cls, key: key, vdesc: vdesc }
	vm.inner.upd_states[r.id] = st
	return st
}

// AIAState backs AtomicIntegerArray/AtomicLongArray; ARAState backs
// AtomicReferenceArray.
@[heap]
pub struct AIAState {
pub mut:
	mu    &sync.Mutex
	items []i64
}

@[heap]
pub struct ARAState {
pub mut:
	mu    &sync.Mutex
	items []JavaValue
}

pub fn (mut vm Vm) aia_state_for(r ObjectRef, n int) &AIAState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.aia_states[r.id] {
		return st
	}
	st := &AIAState{ mu: sync.new_mutex(), items: []i64{len: n, init: 0} }
	vm.inner.aia_states[r.id] = st
	return st
}

pub fn (mut vm Vm) ara_state_for(r ObjectRef, n int) &ARAState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.ara_states[r.id] {
		return st
	}
	mut items := []JavaValue{len: n, init: null_value()}
	st := &ARAState{ mu: sync.new_mutex(), items: items }
	vm.inner.ara_states[r.id] = st
	return st
}

// FileHandle boxes an os.File so open streams survive the opening native's
// return (os.create/open yield a File VALUE; storing a &local would dangle).
@[heap]
pub struct FileHandle {
pub mut:
	f os.File
}

// BASState backs ByteArrayInputStream (data + cursor).
@[heap]
pub struct BASState {
pub mut:
	mu   &sync.Mutex
	data []u8
	pos  int
}

// file_stream_of_unlocked fetches an open host file handle for a stream
// instance (callers manage locking).
pub fn (mut vm Vm) file_stream_of_unlocked(r ObjectRef) ?&FileHandle {
	if h := vm.inner.file_streams[r.id] {
		return h
	}
	return none
}

// file_stream_set stores/overwrites an open host file handle.
pub fn (mut vm Vm) file_stream_set(r ObjectRef, f os.File) {
	vm.inner.juc_sync.lock()
	vm.inner.file_streams[r.id] = &FileHandle{ f: f }
	vm.inner.juc_sync.unlock()
}

// file_stream_take removes and returns the open handle for a stream instance
// (close path).
pub fn (mut vm Vm) file_stream_take(r ObjectRef) ?&FileHandle {
	vm.inner.juc_sync.lock()
	defer {
		vm.inner.juc_sync.unlock()
	}
	mut h := ?&FileHandle(none)
	if found := vm.inner.file_streams[r.id] {
		h = found
	}
	vm.inner.file_streams.delete(r.id)
	return h
}

pub fn (mut vm Vm) bas_state_for(r ObjectRef, data []u8) &BASState {
	juc_state_lock(mut vm)
	defer {
		juc_state_unlock(mut vm)
	}
	if st := vm.inner.bas_states[r.id] {
		return st
	}
	st := &BASState{ mu: sync.new_mutex(), data: data }
	vm.inner.bas_states[r.id] = st
	return st
}

// juc_thread_by_id looks up a thread state by numeric id (for detached
// worker threads that captured only the id).
pub fn (vm &Vm) juc_thread_by_id(id u64) ?&ThreadState {
	if ts := vm.inner.threads[id] {
		return ts
	}
	return none
}

// make_byte_array allocates a Java byte[] carrying `data`.
pub fn (mut vm Vm) make_byte_array(data []u8, mut ts &ThreadState) !JavaValue {
	arr := vm.alloc_array(.byte, '[B', data.len) or { return err }
	mut ao := vm.heap(arr) or { return err }
	for i, b in data {
		ao.arr[i] = JavaValue{ kind: .byte, i: i64(b) }
	}
	return reference_value(arr)
}

// make_byte_array_stream wraps bytes in a java/io/ByteArrayInputStream.
pub fn (mut vm Vm) make_byte_array_stream(data []u8, mut ts &ThreadState) !JavaValue {
	ref := vm.alloc_instance('java/io/ByteArrayInputStream', 0) or { return err }
	_ = vm.bas_state_for(ref, data)
	return reference_value(ref)
}
