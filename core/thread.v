module core

import sync
import time

// Java threading: per-thread interpreter state, recursive object monitors
// (monitorenter/synchronized), Object.wait/notify via per-waiter channels,
// Thread lifecycle on V spawn threads.

@[heap]
pub struct ThreadState {
pub:
	id         u64
	vm         &Vm
	thread_ref ObjectRef // the java/lang/Thread instance (0 for the implicit main state)
pub mut:
	runnable       ObjectRef
	depth          int
	started        bool
	terminated     bool
	daemon         bool
	interrupt_flag bool
	frames         []FrameSnapshot
	waiting        bool
	wait_ch        chan bool
	park_permit    bool // LockSupport unpark credit
	parked         bool
	park_ch        chan bool // LockSupport park wake channel
	tlr_seed       ?i64 // ThreadLocalRandom per-thread generator state
	context_loader ObjectRef // Thread context ClassLoader instance (0 = bootstrap)
	// hot-path caches (heap ids are stable forever, so a single-entry
	// memo per thread is always valid and needs no locking)
	hcache_id  u64
	hcache_obj &HeapObject = unsafe { nil }
	sj_id      u64
	sj_h       ?&JNHandle
}

@[heap]
pub struct Monitor {
pub:
	mu   &sync.Mutex
	cond &sync.Cond
pub mut:
	owner   u64
	count   u32
	waiters []chan bool
}

// monitor_for returns (creating if needed) the monitor for an object.
fn (mut vm Vm) monitor_for(r ObjectRef) !&Monitor {
	vm.inner.monitors_sync.lock()
	defer {
		vm.inner.monitors_sync.unlock()
	}
	if m := vm.inner.monitors[r.id] {
		return m
	}
	mu := sync.new_mutex()
	m := &Monitor{ mu: mu, cond: sync.new_cond(mu) }
	vm.inner.monitors[r.id] = m
	return m
}

// monitor_enter acquires the (recursive) monitor of an object.
pub fn (mut vm Vm) monitor_enter(r ObjectRef, mut ts &ThreadState) ! {
	if r.id == 0 {
		return VmError{ kind: .runtime, message: 'monitor enter on null', offset: -1 }
	}
	mut m := vm.monitor_for(r)!
	m.mu.lock()
	for m.owner != 0 && m.owner != ts.id {
		m.cond.wait()
	}
	m.owner = ts.id
	m.count++
	m.mu.unlock()
}

// monitor_exit releases one level of the monitor. Errors surface as Java
// IllegalMonitorStateException at the monitorexit call site.
pub fn (mut vm Vm) monitor_exit(r ObjectRef, mut ts &ThreadState) ! {
	if r.id == 0 {
		return VmError{ kind: .runtime, message: 'monitor exit on null', offset: -1 }
	}
	mut m := vm.monitor_for(r)!
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if m.owner != ts.id {
		return VmError{ kind: .runtime, message: 'monitor exit without ownership', offset: -1 }
	}
	m.count--
	if m.count == 0 {
		m.owner = 0
		m.cond.signal()
	}
}

// monitor_wait implements Object.wait: releases the monitor, blocks until
// notify/notifyAll/timeout/interrupt, re-acquires with the saved depth.
// Returns true if notified, false on timeout.
pub fn (mut vm Vm) monitor_wait(r ObjectRef, mut ts &ThreadState, timeout_ms i64) !bool {
	if r.id == 0 {
		return VmError{ kind: .runtime, message: 'wait on null', offset: -1 }
	}
	mut m := vm.monitor_for(r)!
	m.mu.lock()
	if m.owner != ts.id {
		m.mu.unlock()
		return VmError{ kind: .runtime, message: 'wait without monitor ownership', offset: -1 }
	}
	saved := m.count
	m.owner = 0
	m.count = 0
	ch := chan bool{cap: 1}
	m.waiters << ch
	m.cond.broadcast()
	m.mu.unlock()

	ts.waiting = true
	ts.wait_ch = ch
	mut notified := false
	mut interrupted := false
	if timeout_ms < 0 {
		v := <-ch
		notified = v
		interrupted = !v
	} else {
		deadline := time.now().unix_milli() + timeout_ms
		for {
			mut v := false
			if ch.try_pop(mut v) == .success {
				notified = v
				interrupted = !v
				break
			}
			if ts.interrupt_flag {
				interrupted = true
				break
			}
			if time.now().unix_milli() >= deadline {
				break
			}
			time.sleep(1 * time.millisecond)
		}
	}
	ts.waiting = false

	// re-acquire the monitor with the saved recursion depth
	m.mu.lock()
	for m.owner != 0 && m.owner != ts.id {
		m.cond.wait()
	}
	m.owner = ts.id
	m.count = saved
	m.mu.unlock()

	if interrupted {
		ts.interrupt_flag = false
		return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'wait interrupted')
	}
	return notified
}

// monitor_notify wakes one or all waiters; requires monitor ownership.
pub fn (mut vm Vm) monitor_notify(r ObjectRef, mut ts &ThreadState, all bool) ! {
	if r.id == 0 {
		return VmError{ kind: .runtime, message: 'notify on null', offset: -1 }
	}
	mut m := vm.monitor_for(r)!
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if m.owner != ts.id {
		return VmError{ kind: .runtime, message: 'notify without monitor ownership', offset: -1 }
	}
	if all {
		for w in m.waiters {
			w.try_push(true)
		}
		m.waiters.clear()
	} else if m.waiters.len > 0 {
		w := m.waiters[0]
		m.waiters.delete(0)
		w.try_push(true)
	}
}

// --------------------------------------------------------------------------
// Thread lifecycle
// --------------------------------------------------------------------------

pub fn (mut vm Vm) new_thread_state(thread_ref ObjectRef) !&ThreadState {
	vm.inner.threads_sync.lock()
	id := vm.inner.next_thread_id
	vm.inner.next_thread_id++
	vm.inner.threads_sync.unlock()
	ts := &ThreadState{ id: id, vm: vm, thread_ref: thread_ref, park_ch: chan bool{cap: 1} }
	vm.inner.threads_sync.lock()
	vm.inner.threads[id] = ts
	if thread_ref.id != 0 {
		vm.inner.thread_by_ref[thread_ref.id] = ts
	}
	vm.inner.threads_sync.unlock()
	return ts
}

// thread_start spawns the OS thread for a java.lang.Thread instance.
// Default: cached worker pool (config.pooled_threads) — on Windows the
// pool's reuse beats 1:1 thread spawn; -no-pool selects direct spawn.
pub fn (mut vm Vm) thread_start(mut ts &ThreadState) ! {
	if ts.started {
		return vm.throw_java(mut ts, 'java/lang/IllegalThreadStateException', 'thread already started')
	}
	ts.started = true
	if vm.inner.config.pooled_threads {
		vm.inner.tpool_mu.lock()
		vm.inner.tpool_pending << ts.id
		need := vm.inner.tpool_idle == 0
		vm.inner.tpool_wqueue.wake_first()
		vm.inner.tpool_mu.unlock()
		if need {
			vm.tpool_spawn_worker()
		}
		return
	}
	$if debug_vm ? {
		eprintln('thread_start: spawning ${ts.id} runnable=${ts.runnable.id}')
	}
	// spawn with immutable captures only (by value) — mutable captures of a
	// mut param alias the caller's frame slot, which dies at return
	the_vm := vm
	tid := ts.id
	spawn fn [the_vm, tid] () {
		thread_entry(the_vm, tid)
	}()
	$if debug_vm ? {
		eprintln('thread_start: spawned ${tid}')
	}
}

// tpool_spawn_worker starts one daemon pool worker: it pops Java-thread
// task ids and runs their bodies (run_thread_body_by_id + finish_thread),
// parking on the pool queue when idle.
pub fn (mut vm Vm) tpool_spawn_worker() {
	tref := vm.alloc_instance('java/lang/Thread', 0) or { return }
	mut wts := vm.new_thread_state(tref) or { return }
	wts.daemon = true // pooled workers must never keep the VM alive
	the_vm := vm
	wid := wts.id
	spawn fn [the_vm, wid] () {
		mut vm := the_vm
		_ = wid
		for {
			mut tsid := u64(0)
			vm.inner.tpool_mu.lock()
			if vm.inner.tpool_pending.len > 0 {
				tsid = vm.inner.tpool_pending[0]
				vm.inner.tpool_pending.delete(0)
				vm.inner.tpool_mu.unlock()
			} else {
				// park: register our wake channel FIRST, then block on a
				// true channel receive (no timer polling — time.sleep(1ms)
				// rounds to ~15ms on Windows and would cap request rate)
				ch, _ := vm.inner.tpool_wqueue.enqueue()
				vm.inner.tpool_idle++
				vm.inner.tpool_mu.unlock()
				<-ch
				vm.inner.tpool_mu.lock()
				vm.inner.tpool_idle--
				vm.inner.tpool_mu.unlock()
				continue
			}
			vm.run_thread_body_by_id(tsid) or {
				vm_print_uncaught_by_id(vm, tsid, err)
			}
			vm.finish_thread(tsid)
		}
	}()
}

// thread_entry runs a Java thread body. Immutable params only — the Vm
// pointer is heap-stable and V allows mut-method calls through immutable
// bindings of heap objects.
fn thread_entry(vmp &Vm, tsid u64) bool {
	$if debug_vm ? {
		eprintln('thread ${tsid} entered')
	}
	vmp.run_thread_body_by_id(tsid) or {
		$if debug_vm ? {
			eprintln('thread ${tsid} body error: ${err}')
		}
		vm_print_uncaught_by_id(vmp, tsid, err)
	}
	$if debug_vm ? {
		eprintln('thread ${tsid} body done')
	}
	vmp.finish_thread(tsid)
	return true
}

// run_thread_body_by_id looks up the thread state (mutable binding from the
// map) and runs its Java body.
fn (mut vm Vm) run_thread_body_by_id(tsid u64) ! {
	vm.inner.threads_sync.lock()
	mut ts := vm.inner.threads[tsid] or {
		vm.inner.threads_sync.unlock()
		return VmError{ kind: .runtime, message: 'thread state ${tsid} missing', offset: -1 }
	}
	vm.inner.threads_sync.unlock()
	vm.run_thread_body(mut ts)!
}

fn (mut vm Vm) finish_thread(tsid u64) {
	vm.inner.threads_sync.lock()
	mut ts := vm.inner.threads[tsid] or {
		vm.inner.threads_sync.unlock()
		return
	}
	ts.terminated = true
	vm.inner.threads_sync.unlock()
	if ts.thread_ref.id != 0 {
		vm.monitor_notify(ts.thread_ref, mut ts, true) or {}
	}
}

fn vm_print_uncaught_by_id(vmp &Vm, tsid u64, err IError) {
	vmp.inner.threads_sync.lock()
	mut ts := vmp.inner.threads[tsid] or {
		vmp.inner.threads_sync.unlock()
		return
	}
	vmp.inner.threads_sync.unlock()
	vmp.print_uncaught(mut ts, err)
}

fn (mut vm Vm) run_thread_body(mut ts &ThreadState) ! {
	target := if ts.runnable.id != 0 { ts.runnable } else { ts.thread_ref }
	o := vm.heap(target)!
	cls := o.class_name
	$if debug_vm ? {
		eprintln('thread ${ts.id} running ${cls}.run')
	}
	if o.lambda != none {
		// lambda Runnable: dispatch to the lambda implementation
		lam := o.lambda or { return VmError{ kind: .runtime, message: 'bad lambda state', offset: -1 } }
		vm.call_lambda(lam, [], mut ts)!
	} else {
		vm.invoke_instance_by_name(cls, 'run', '()V', target, [], mut ts)!
	}
	$if debug_vm ? {
		eprintln('thread ${ts.id} run returned')
	}
}

// thread_sleep implements Thread.sleep (interruptible, in slices).
pub fn (mut vm Vm) thread_sleep(mut ts &ThreadState, ms i64) ! {
	deadline := time.now().unix_milli() + ms
	for {
		if ts.interrupt_flag {
			ts.interrupt_flag = false
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'sleep interrupted')
		}
		now := time.now().unix_milli()
		if now >= deadline {
			return
		}
		remaining := deadline - now
		step := if remaining > 5 { i64(5) } else { remaining }
		if step <= 0 {
			return
		}
		time.sleep(time.Duration(step) * time.millisecond)
	}
}

// thread_interrupt sets the flag and wakes a waiting thread.
pub fn (mut vm Vm) thread_interrupt(mut target &ThreadState) {
	target.interrupt_flag = true
	if target.waiting {
		target.wait_ch.try_push(false)
	}
	// LockSupport parkers wake on interrupt too (flag stays set)
	target.park_ch.try_push(false)
}

// thread_join polls the target's terminated flag; interruptible.
pub fn (mut vm Vm) thread_join(mut waiter &ThreadState, target_ref ObjectRef, timeout_ms i64) ! {
	mut tts := ?&ThreadState(none)
	vm.inner.threads_sync.lock()
	tts = vm.inner.thread_by_ref[target_ref.id] or { none }
	vm.inner.threads_sync.unlock()
	if t := tts {
		deadline := if timeout_ms > 0 { time.now().unix_milli() + timeout_ms } else { i64(0) }
		for {
			if t.terminated {
				return
			}
			if waiter.interrupt_flag {
				waiter.interrupt_flag = false
				return vm.throw_java(mut waiter, 'java/lang/InterruptedException', 'join interrupted')
			}
			if deadline > 0 && time.now().unix_milli() >= deadline {
				return
			}
			time.sleep(2 * time.millisecond)
		}
	}
	// unknown thread reference: already dead or foreign — return quietly
}

// thread_state_of maps a java.lang.Thread instance to its ThreadState.
pub fn (mut vm Vm) thread_state_of(r ObjectRef) ?&ThreadState {
	if r.id == 0 {
		return none
	}
	vm.inner.threads_sync.lock()
	defer {
		vm.inner.threads_sync.unlock()
	}
	return vm.inner.thread_by_ref[r.id] or { none }
}

// print_uncaught reports an uncaught Java exception on a worker thread.
pub fn (mut vm Vm) print_uncaught(mut ts &ThreadState, err IError) {
	msg := 'Exception in thread "${ts.id}" ${err.msg()}'
	if sink := vm.inner.config.sink_stderr {
		sink(vm, msg)
	} else {
		eprintln(msg)
	}
}

// thread_state_of_mut returns a mutable binding for natives that mutate
// thread state (V mutability requires a mutable binding).
pub fn (mut vm Vm) thread_state_of_mut(r ObjectRef) ?&ThreadState {
	if r.id == 0 {
		return none
	}
	vm.inner.threads_sync.lock()
	defer {
		vm.inner.threads_sync.unlock()
	}
	if ts := vm.inner.thread_by_ref[r.id] {
		return ts
	}
	return none
}
