module core

import sync

// ForkJoinPool work-stealing engine. Worker deques are mutex-guarded (not
// CAS-based — contention is acceptable at plugin scale): the owner pops LIFO
// from the tail, thieves pop FIFO from the front. Joining threads run a
// bounded helping pass (execute one queued/stolen task) before parking.

@[heap]
pub struct FJDeque {
pub mut:
	mu    &sync.Mutex
	items []ObjectRef
}

@[heap]
pub struct FJWorker {
pub:
	idx     int
	tid     u64
	deque   &FJDeque
	pool_id u64
}

@[heap]
pub struct FJPool {
pub mut:
	mu          &sync.Mutex
	parallelism int
	workers     []&FJWorker
	submissions &FJDeque
	shutdown    bool
	termin      bool
	term_q      &WaitQueue
	event_q     &WaitQueue
	common      bool
}

// FJTState is the completion state of a ForkJoinTask.
// kind: 0 RecursiveAction (compute()V), 1 RecursiveTask (compute()Object),
// 2 callable, 3 runnable.
@[heap]
pub struct FJTState {
pub mut:
	mu        &sync.Mutex
	done      bool
	ok        bool
	result    JavaValue
	exc_msg   string
	cancelled bool
	kind      int
	callable  ObjectRef
	runnable  ObjectRef
	done_q    &WaitQueue
}

fn fj_lock(mut vm Vm) {
	vm.inner.juc_sync.lock()
}

fn fj_unlock(mut vm Vm) {
	vm.inner.juc_sync.unlock()
}

pub fn (mut vm Vm) fj_pool_for(r ObjectRef, parallelism int) &FJPool {
	fj_lock(mut vm)
	defer {
		fj_unlock(mut vm)
	}
	if p := vm.inner.fj_pools[r.id] {
		return p
	}
	p := &FJPool{
		mu:          sync.new_mutex()
		parallelism: parallelism
		submissions: &FJDeque{ mu: sync.new_mutex() }
		term_q:      &WaitQueue{}
		event_q:     &WaitQueue{}
	}
	vm.inner.fj_pools[r.id] = p
	return p
}

pub fn (mut vm Vm) fj_task_for(r ObjectRef, kind int) &FJTState {
	fj_lock(mut vm)
	defer {
		fj_unlock(mut vm)
	}
	if st := vm.inner.fj_tasks[r.id] {
		return st
	}
	st := &FJTState{ mu: sync.new_mutex(), kind: kind, result: null_value(), done_q: &WaitQueue{} }
	vm.inner.fj_tasks[r.id] = st
	return st
}

// fj_worker_of_tid returns the pool worker running on this thread, if any.
pub fn (mut vm Vm) fj_worker_of_tid(tid u64) ?&FJWorker {
	fj_lock(mut vm)
	defer {
		fj_unlock(mut vm)
	}
	if w := vm.inner.fj_worker_by_tid[tid] {
		return w
	}
	return none
}

// fj_common_pool_ref returns (creating on first use) the common pool.
pub fn (mut vm Vm) fj_common_pool_ref() ObjectRef {
	fj_lock(mut vm)
	if vm.inner.fj_common.id != 0 {
		common := vm.inner.fj_common
		fj_unlock(mut vm)
		return common
	}
	fj_unlock(mut vm)
	// allocate outside the registry lock (allocates the java instance)
	ref := vm.alloc_instance('java/util/concurrent/ForkJoinPool', 0) or { return ObjectRef{ id: 0 } }
	_ = vm.fj_pool_for(ref, 4)
	fj_lock(mut vm)
	if vm.inner.fj_common.id == 0 {
		vm.inner.fj_common = ref
	}
	common := vm.inner.fj_common
	fj_unlock(mut vm)
	return common
}

// --------------------------------------------------------------------------
// deque operations
// --------------------------------------------------------------------------

// fj_pop_local pops LIFO from the worker's own deque.
fn fj_pop_local(mut vm Vm, w &FJWorker) ?ObjectRef {
	w.deque.mu.lock()
	defer {
		w.deque.mu.unlock()
	}
	if w.deque.items.len == 0 {
		return none
	}
	v := w.deque.items[w.deque.items.len - 1]
	w.deque.items.delete(w.deque.items.len - 1)
	return v
}

// fj_steal pops FIFO from another worker's deque or the submissions queue.
fn fj_steal(mut vm Vm, p &FJPool, w &FJWorker) ?ObjectRef {
	for cand in p.workers {
		if cand.idx == w.idx {
			continue
		}
		cand.deque.mu.lock()
		if cand.deque.items.len > 0 {
			v := cand.deque.items[0]
			cand.deque.items.delete(0)
			cand.deque.mu.unlock()
			return v
		}
		cand.deque.mu.unlock()
	}
	p.submissions.mu.lock()
	defer {
		p.submissions.mu.unlock()
	}
	if p.submissions.items.len > 0 {
		v := p.submissions.items[0]
		p.submissions.items.delete(0)
		return v
	}
	return none
}

// fj_take_task removes a specific task from a pool's deques (join helping:
// executing the target itself counts as progress).
fn fj_take_task(mut vm Vm, p &FJPool, target ObjectRef) bool {
	for cand in p.workers {
		cand.deque.mu.lock()
		for i, t in cand.deque.items {
			if t.id == target.id {
				cand.deque.items.delete(i)
				cand.deque.mu.unlock()
				return true
			}
		}
		cand.deque.mu.unlock()
	}
	p.submissions.mu.lock()
	for i, t in p.submissions.items {
		if t.id == target.id {
			p.submissions.items.delete(i)
			p.submissions.mu.unlock()
			return true
		}
	}
	p.submissions.mu.unlock()
	return false
}

// --------------------------------------------------------------------------
// worker lifecycle
// --------------------------------------------------------------------------

// fj_run_worker is the worker main loop.
pub fn (mut vm Vm) fj_run_worker(tid u64) {
	mut w := ?&FJWorker(none)
	if found := vm.fj_worker_of_tid(tid) {
		w = found
	}
	mut worker := w or { return }
	mut p := vm.fj_pool_for(ObjectRef{ id: worker.pool_id }, 0)
	mut ts := vm.juc_thread_by_id(tid) or { return }
	for {
		mut task := ?ObjectRef(none)
		if t := fj_pop_local(mut vm, worker) {
			task = t
		} else if t := fj_steal(mut vm, p, worker) {
			task = t
		}
		if t := task {
			vm.fj_execute(t, mut ts)
			continue
		}
		p.mu.lock()
		if p.shutdown {
			p.mu.unlock()
			vm.fj_worker_exit(mut p, tid)
			return
		}
		p.mu.unlock()
		ch, _ := p.event_q.enqueue()
		juc_park(ch, mut ts, -1)
	}
}

// fj_worker_exit decrements the worker set; the last one latches termination.
fn (mut vm Vm) fj_worker_exit(mut p &FJPool, tid u64) {
	p.mu.lock()
	for i, w in p.workers {
		if w.tid == tid {
			p.workers.delete(i)
			break
		}
	}
	remaining := p.workers.len
	if remaining == 0 {
		p.termin = true
	}
	p.mu.unlock()
	if remaining == 0 {
		p.term_q.wake_all()
	}
	fj_lock(mut vm)
	vm.inner.fj_worker_by_tid.delete(tid)
	fj_unlock(mut vm)
	vm.juc_finish_thread(tid)
}

// fj_ensure_workers spawns missing pool workers (eager up to parallelism).
pub fn (mut vm Vm) fj_ensure_workers(pool_ref ObjectRef, mut ts &ThreadState) {
	mut p := vm.fj_pool_for(pool_ref, 0)
	p.mu.lock()
	missing := p.parallelism - p.workers.len
	p.mu.unlock()
	for i := 0; i < missing; i++ {
		vm.fj_spawn_worker(pool_ref)
	}
}

pub fn (mut vm Vm) fj_spawn_worker(pool_ref ObjectRef) {
	tref := vm.alloc_instance('java/lang/Thread', 0) or { return }
	mut ts := vm.new_thread_state(tref) or { return }
	mut p := vm.fj_pool_for(pool_ref, 0)
	p.mu.lock()
	idx := p.workers.len
	deque := &FJDeque{ mu: sync.new_mutex() }
	w := &FJWorker{ idx: idx, tid: ts.id, deque: deque, pool_id: pool_ref.id }
	p.workers << w
	p.mu.unlock()
	fj_lock(mut vm)
	vm.inner.fj_worker_by_tid[ts.id] = w
	fj_unlock(mut vm)
	the_vm := vm
	tid := ts.id
	spawn fn [the_vm, tid] () {
		mut vm := the_vm
		vm.fj_run_worker(tid)
	}()
}

// --------------------------------------------------------------------------
// task execution + completion
// --------------------------------------------------------------------------

// fj_execute runs a ForkJoinTask body and completes its state.
pub fn (mut vm Vm) fj_execute(task ObjectRef, mut ts &ThreadState) {
	mut st := vm.fj_task_for(task, 0)
	st.mu.lock()
	if st.done {
		st.mu.unlock()
		return
	}
	kind := st.kind
	callable := st.callable
	runnable := st.runnable
	st.mu.unlock()
	o := vm.heap(task) or { return }
	mut r := null_value()
	mut ok := true
	mut emsg := ''
	if kind == 2 {
		r = vm.invoke_virtual_dispatch(callable, o.class_name, none, 'call', '()Ljava/lang/Object;', [], mut ts) or {
			ok = false
			emsg = '${err}'
			null_value()
		}
	} else if kind == 3 {
		vm.invoke_virtual_dispatch(runnable, o.class_name, none, 'run', '()V', [], mut ts) or {
			ok = false
			emsg = '${err}'
		}
	} else if kind == 0 || kind == 1 {
		// user compute() overrides carry covariant descriptors (e.g.
		// ()Ljava/lang/Long;) — resolve the real one by name
		rc := vm.resolve_class(o.class_name) or { return }
		mut cdesc := '()Ljava/lang/Object;'
		if kind == 0 {
			cdesc = '()V'
		}
		for k, _ in rc.methods_by_key {
			if k.starts_with('compute:') {
				cdesc = k['compute:'.len..]
				break
			}
		}
		if kind == 1 {
			r = vm.invoke_virtual_dispatch(task, o.class_name, none, 'compute', cdesc, [], mut ts) or {
				ok = false
				emsg = '${err}'
				null_value()
			}
		} else {
			vm.invoke_virtual_dispatch(task, o.class_name, none, 'compute', cdesc, [], mut ts) or {
				ok = false
				emsg = '${err}'
			}
		}
	} else {
		vm.invoke_virtual_dispatch(task, o.class_name, none, 'compute', '()V', [], mut ts) or {
			ok = false
			emsg = '${err}'
		}
	}
	vm.fj_complete(task, r, ok, emsg)
}

// fj_complete latches the terminal state and wakes joiners. false if done.
pub fn (mut vm Vm) fj_complete(task ObjectRef, result JavaValue, ok bool, emsg string) bool {
	mut st := vm.fj_task_for(task, 0)
	st.mu.lock()
	if st.done {
		st.mu.unlock()
		return false
	}
	st.done = true
	st.ok = ok
	st.result = result
	st.exc_msg = emsg
	st.mu.unlock()
	st.done_q.wake_all()
	return true
}

// fj_help_once runs one queued/stolen task on the joining worker; true when
// progress was made (or the target itself was found and executed).
pub fn (mut vm Vm) fj_help_once(mut ts &ThreadState, target ObjectRef) bool {
	mut w := ?&FJWorker(none)
	if found := vm.fj_worker_of_tid(ts.id) {
		w = found
	}
	mut worker := w or { return false }
	mut p := vm.fj_pool_for(ObjectRef{ id: worker.pool_id }, 0)
	if fj_take_task(mut vm, p, target) {
		vm.fj_execute(target, mut ts)
		return true
	}
	mut task := ?ObjectRef(none)
	if t := fj_pop_local(mut vm, worker) {
		task = t
	} else if t := fj_steal(mut vm, p, worker) {
		task = t
	}
	if t := task {
		vm.fj_execute(t, mut ts)
		return true
	}
	return false
}

// fj_join completes-joins a task: helping while the caller is a worker,
// otherwise (and after helping yields nothing) blocking on the done queue.
pub fn (mut vm Vm) fj_join(task ObjectRef, mut ts &ThreadState) !JavaValue {
	mut st := vm.fj_task_for(task, 0)
	for {
		st.mu.lock()
		if st.done {
			r := st.result
			ok := st.ok
			emsg := st.exc_msg
			canc := st.cancelled
			st.mu.unlock()
			if canc {
				return vm.throw_java(mut ts, 'java/util/concurrent/CancellationException', 'task cancelled')
			}
			if !ok {
				return vm.throw_java(mut ts, 'java/util/concurrent/ExecutionException', emsg)
			}
			return r
		}
		st.mu.unlock()
		if vm.fj_help_once(mut ts, task) {
			continue
		}
		ch, token := st.done_q.enqueue()
		pr := juc_park(ch, mut ts, -1)
		if pr != .wake {
			st.done_q.remove(token)
			continue
		}
	}
}

// fj_fork places a task: the calling worker's own deque (LIFO tail), or the
// common pool's submission queue for outside callers. Then wakes an idler.
pub fn (mut vm Vm) fj_fork(task ObjectRef, mut ts &ThreadState, task_kind int) {
	mut st := vm.fj_task_for(task, task_kind)
	st.mu.lock()
	st.kind = task_kind
	st.mu.unlock()
	mut w := ?&FJWorker(none)
	if found := vm.fj_worker_of_tid(ts.id) {
		w = found
	}
	if mut worker := w {
		mut dw := worker.deque
		dw.mu.lock()
		dw.items << task
		dw.mu.unlock()
		mut p := vm.fj_pool_for(ObjectRef{ id: worker.pool_id }, 0)
		p.event_q.wake_first()
		return
	}
	common := vm.fj_common_pool_ref()
	mut p := vm.fj_pool_for(common, 0)
	vm.fj_ensure_workers(common, mut ts)
	p.submissions.mu.lock()
	p.submissions.items << task
	p.submissions.mu.unlock()
	p.event_q.wake_first()
}

// fj_submit queues onto an explicit pool's submission queue.
pub fn (mut vm Vm) fj_submit(pool_ref ObjectRef, task ObjectRef, mut ts &ThreadState, task_kind int) ! {
	mut st := vm.fj_task_for(task, task_kind)
	st.mu.lock()
	st.kind = task_kind
	st.mu.unlock()
	mut p := vm.fj_pool_for(pool_ref, 0)
	p.mu.lock()
	if p.shutdown {
		p.mu.unlock()
		return vm.throw_java(mut ts, 'java/util/concurrent/RejectedExecutionException', 'pool shut down')
	}
	p.mu.unlock()
	vm.fj_ensure_workers(pool_ref, mut ts)
	p.submissions.mu.lock()
	p.submissions.items << task
	p.submissions.mu.unlock()
	p.event_q.wake_first()
}

// fj_shutdown stops intake and wakes workers (they drain, then exit).
pub fn (mut vm Vm) fj_shutdown(pool_ref ObjectRef) {
	mut p := vm.fj_pool_for(pool_ref, 0)
	p.mu.lock()
	p.shutdown = true
	p.mu.unlock()
	p.event_q.wake_all()
}
