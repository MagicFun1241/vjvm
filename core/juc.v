module core

import sync
import time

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
// CF's outcome verbatim), 5 whenComplete.
@[heap]
pub struct CFDep {
pub:
	target_ref ObjectRef
	lam        ObjectRef
	kind       int
}

@[heap]
pub struct CFState {
pub mut:
	mu        &sync.Mutex
	kind      CFStateKind
	result    JavaValue
	exc_msg   string
	cancelled bool
	queue     &WaitQueue
	deps      []CFDep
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

// juc_thread_by_id looks up a thread state by numeric id (for detached
// worker threads that captured only the id).
pub fn (vm &Vm) juc_thread_by_id(id u64) ?&ThreadState {
	if ts := vm.inner.threads[id] {
		return ts
	}
	return none
}
