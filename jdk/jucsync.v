module jdk

import vjvm.core
import time

// Synchronizers: Semaphore, CyclicBarrier, Exchanger, ReentrantReadWriteLock.
// Waiters park on per-object WaitQueues and re-claim under the state mutex
// after every wake.

// --------------------------------------------------------------------------
// Semaphore
// --------------------------------------------------------------------------

// sem_acquire blocks until n permits are free. false = timeout.
fn sem_acquire(mut vm core.Vm, mut st &core.SEMState, n i64, mut ts &core.ThreadState, timed_ms i64, interruptible bool) !bool {
	deadline := core.juc_deadline(timed_ms)
	for {
		st.mu.lock()
		if st.permits >= n {
			st.permits -= n
			st.mu.unlock()
			return true
		}
		ch, token := st.queue.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.queue.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			if interruptible {
				return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'acquire interrupted')
			}
			if deadline >= 0 && time.now().unix_milli() >= deadline {
				return false
			}
			continue
		}
		return false
	}
}

fn sem_release(mut st &core.SEMState, n i64) {
	st.mu.lock()
	st.permits += n
	st.mu.unlock()
	st.queue.wake_all()
}

fn register_semaphore(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/Semaphore'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'permits < 0')
				}
				_ = vm.sem_state_for(ctx.receiver, args[0].i, false)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(IZ)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'permits < 0')
				}
				_ = vm.sem_state_for(ctx.receiver, args[0].i, args[1].i != 0)
				return core.void_value()
			}),
			core.jdk_method('acquire', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				_ = sem_acquire(mut vm, mut st, 1, mut ctx.thread, -1, true)!
				return core.void_value()
			}),
			core.jdk_method('acquire', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'permits < 0')
				}
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				_ = sem_acquire(mut vm, mut st, args[0].i, mut ctx.thread, -1, true)!
				return core.void_value()
			}),
			core.jdk_method('acquireUninterruptibly', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				_ = sem_acquire(mut vm, mut st, 1, mut ctx.thread, -1, false)!
				return core.void_value()
			}),
			core.jdk_method('tryAcquire', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.permits > 0 {
					st.permits--
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('tryAcquire', '(JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				ok := sem_acquire(mut vm, mut st, 1, mut ctx.thread, ms, true)!
				return core.bool_value(ok)
			}),
			core.jdk_method('tryAcquire', '(I)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.permits >= args[0].i {
					st.permits -= args[0].i
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('tryAcquire', '(IJLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				ok := sem_acquire(mut vm, mut st, args[0].i, mut ctx.thread, ms, true)!
				return core.bool_value(ok)
			}),
			core.jdk_method('release', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				sem_release(mut st, 1)
				return core.void_value()
			}),
			core.jdk_method('release', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'permits < 0')
				}
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				sem_release(mut st, args[0].i)
				return core.void_value()
			}),
			core.jdk_method('drainPermits', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				p := st.permits
				st.permits = 0
				return core.int_value(int(p))
			}),
			core.jdk_method('availablePermits', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.int_value(int(st.permits))
			}),
			core.jdk_method('isFair', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				return core.bool_value(st.fair)
			}),
			core.jdk_method('hasQueuedThreads', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.sem_state_for(ctx.receiver, 0, false)
				return core.bool_value(st.queue.has_live())
			}),
		]
	)
}

// --------------------------------------------------------------------------
// CyclicBarrier
// --------------------------------------------------------------------------

fn register_cyclic_barrier(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/BrokenBarrierException', 'java/lang/RuntimeException'))
	vm.register_jdk_class(
		name:    'java/util/concurrent/CyclicBarrier'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'parties <= 0')
				}
				_ = vm.cb_state_for(ctx.receiver, int(args[0].i), core.null_ref)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(ILjava/lang/Runnable;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'parties <= 0')
				}
				_ = vm.cb_state_for(ctx.receiver, int(args[0].i), args[1].ref)
				return core.void_value()
			}),
			core.jdk_method('await', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				idx := cb_await(mut vm, ctx.receiver, mut ctx.thread, -1)!
				return core.int_value(idx)
			}),
			core.jdk_method('await', '(JLjava/util/concurrent/TimeUnit;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				idx := cb_await(mut vm, ctx.receiver, mut ctx.thread, ms)!
				return core.int_value(idx)
			}),
			core.jdk_method('reset', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cb_state_for(ctx.receiver, 0, core.null_ref)
				st.mu.lock()
				st.broken = true
				st.generation++
				st.count = 0
				st.mu.unlock()
				st.queue.wake_all()
				// fresh generation after everyone observed the break
				return core.void_value()
			}),
			core.jdk_method('getNumberWaiting', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cb_state_for(ctx.receiver, 0, core.null_ref)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.int_value(st.count)
			}),
			core.jdk_method('getParties', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cb_state_for(ctx.receiver, 0, core.null_ref)
				return core.int_value(st.parties)
			}),
			core.jdk_method('isBroken', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cb_state_for(ctx.receiver, 0, core.null_ref)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.broken)
			}),
		]
	)
}

// cb_await parks until the barrier trips; returns the arrival index.
fn cb_await(mut vm core.Vm, recv core.ObjectRef, mut ts &core.ThreadState, timed_ms i64) !int {
	mut st := vm.cb_state_for(recv, 0, core.null_ref)
	deadline := core.juc_deadline(timed_ms)
	st.mu.lock()
	if st.broken {
		st.mu.unlock()
		return vm.throw_java(mut ts, 'java/util/concurrent/BrokenBarrierException', 'barrier broken')
	}
	st.count++
	idx := st.count - 1
	my_gen := st.generation
	is_last := st.count == st.parties
	action := st.action
	if is_last {
		st.generation++
		st.count = 0
		st.broken = false
		st.mu.unlock()
		if action.id != 0 {
			call_runnable(mut vm, action, mut ts) or {}
		}
		st.queue.wake_all()
		return idx
	}
	ch, token := st.queue.enqueue()
	st.mu.unlock()
	for {
		pr := core.juc_park(ch, mut ts, deadline)
		st.mu.lock()
		if st.generation != my_gen {
			st.mu.unlock()
			return idx
		}
		if st.broken {
			st.queue.remove(token)
			st.mu.unlock()
			return vm.throw_java(mut ts, 'java/util/concurrent/BrokenBarrierException', 'barrier broken')
		}
		st.mu.unlock()
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.queue.remove(token)
		st.broken = true
		st.mu.unlock()
		st.queue.wake_all()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'await interrupted')
		}
		return vm.throw_java(mut ts, 'java/util/concurrent/TimeoutException', 'barrier timeout')
	}
}

// --------------------------------------------------------------------------
// Exchanger
// --------------------------------------------------------------------------

fn register_exchanger(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/Exchanger'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.ex_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('exchange', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return ex_exchange(mut vm, ctx.receiver, args[0], mut ctx.thread, -1)!
			}),
			core.jdk_method('exchange', '(Ljava/lang/Object;JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				return ex_exchange(mut vm, ctx.receiver, args[0], mut ctx.thread, ms)!
			}),
		]
	)
}

fn ex_exchange(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState, timed_ms i64) !core.JavaValue {
	mut st := vm.ex_state_for(recv)
	deadline := core.juc_deadline(timed_ms)
	st.mu.lock()
	if st.has_a {
		// second arrival completes the exchange
		st.slot_b = v
		st.has_b = true
		st.gen++
		st.mu.unlock()
		st.queue.wake_all()
		return st.slot_a
	}
	st.slot_a = v
	st.has_a = true
	my_gen := st.gen
	ch, token := st.queue.enqueue()
	st.mu.unlock()
	for {
		pr := core.juc_park(ch, mut ts, deadline)
		st.mu.lock()
		if st.gen != my_gen {
			out := st.slot_b
			st.has_a = false
			st.has_b = false
			st.mu.unlock()
			return out
		}
		st.mu.unlock()
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.queue.remove(token)
		st.has_a = false
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'exchange interrupted')
		}
		return vm.throw_java(mut ts, 'java/util/concurrent/TimeoutException', 'exchange timeout')
	}
}

// --------------------------------------------------------------------------
// ReentrantReadWriteLock
// --------------------------------------------------------------------------

fn rrwl_read_lock(mut st &core.RRWLState, mut ts &core.ThreadState) bool {
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.w_owner == 0 {
		st.readers[ts.id] = st.readers[ts.id] or { u32(0) } + 1
		return true
	}
	return false
}

fn rrwl_write_lock(mut st &core.RRWLState, mut ts &core.ThreadState) bool {
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.w_owner == ts.id {
		st.w_count++
		return true
	}
	if st.w_owner == 0 && st.readers.len == 0 {
		st.w_owner = ts.id
		st.w_count = 1
		return true
	}
	return false
}

fn register_rrwl(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/locks/ReadWriteLock', []string{}))
	vm.register_jdk_class(
		name:    'java/util/concurrent/locks/ReentrantReadWriteLock'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/locks/ReadWriteLock']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.rrwl_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.rrwl_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('readLock', '()Ljava/util/concurrent/locks/Lock;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				if st.read_view.id == 0 {
					ref := vm.alloc_instance('java/util/concurrent/locks/ReentrantReadWriteLock$ReadLock', 0)!
					_ = vm.rw_view_for(ref, ctx.receiver, false)
					st.read_view = ref
				}
				v := st.read_view
				st.mu.unlock()
				return core.reference_value(v)
			}),
			core.jdk_method('writeLock', '()Ljava/util/concurrent/locks/Lock;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				if st.write_view.id == 0 {
					ref := vm.alloc_instance('java/util/concurrent/locks/ReentrantReadWriteLock$WriteLock', 0)!
					_ = vm.rw_view_for(ref, ctx.receiver, true)
					st.write_view = ref
				}
				v := st.write_view
				st.mu.unlock()
				return core.reference_value(v)
			}),
			// covariant-return aliases javac emits at call sites
			core.jdk_method('readLock', '()Ljava/util/concurrent/locks/ReentrantReadWriteLock$ReadLock;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.invoke_virtual_dispatch(ctx.receiver, 'java/util/concurrent/locks/ReentrantReadWriteLock', none, 'readLock', '()Ljava/util/concurrent/locks/Lock;', [], mut ctx.thread) or { return err }
			}),
			core.jdk_method('writeLock', '()Ljava/util/concurrent/locks/ReentrantReadWriteLock$WriteLock;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.invoke_virtual_dispatch(ctx.receiver, 'java/util/concurrent/locks/ReentrantReadWriteLock', none, 'writeLock', '()Ljava/util/concurrent/locks/Lock;', [], mut ctx.thread) or { return err }
			}),
			core.jdk_method('getReadHoldCount', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.int_value(int(st.readers[ctx.thread.id] or { u32(0) }))
			}),
			core.jdk_method('getReadLockCount', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				mut total := u32(0)
				for _, c in st.readers {
					total += c
				}
				return core.int_value(int(total))
			}),
			core.jdk_method('isWriteLocked', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.w_owner != 0)
			}),
			core.jdk_method('isWriteLockedByCurrentThread', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.w_owner == ctx.thread.id)
			}),
			core.jdk_method('getWriteHoldCount', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rrwl_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.w_owner != ctx.thread.id {
					return core.int_value(0)
				}
				return core.int_value(int(st.w_count))
			}),
		]
	)
	// the two lock views share the RRWL state via the RWView side table
	view_lock_methods := fn (write bool) []core.JdkMethod {
		mut ms := []core.JdkMethod{}
		ms << core.jdk_method('lock', '()V', fn [write] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut view := vm.rw_view_for(ctx.receiver, core.null_ref, write)
			mut st := vm.rrwl_state_for(view.lock_ref)
			deadline := i64(-1)
			for {
				ok := if write {
					rrwl_write_lock(mut st, mut ctx.thread)
				} else {
					rrwl_read_lock(mut st, mut ctx.thread)
				}
				if ok {
					return core.void_value()
				}
				ch, token := st.queue.enqueue()
				pr := core.juc_park(ch, mut ctx.thread, deadline)
				if pr != .wake {
					st.queue.remove(token)
				}
			}
		})
		ms << core.jdk_method('lockInterruptibly', '()V', fn [write] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut view := vm.rw_view_for(ctx.receiver, core.null_ref, write)
			mut st := vm.rrwl_state_for(view.lock_ref)
			deadline := i64(-1)
			for {
				ok := if write {
					rrwl_write_lock(mut st, mut ctx.thread)
				} else {
					rrwl_read_lock(mut st, mut ctx.thread)
				}
				if ok {
					return core.void_value()
				}
				if ctx.thread.interrupt_flag {
					return vm.throw_java(mut ctx.thread, 'java/lang/InterruptedException', 'lock interrupted')
				}
				ch, token := st.queue.enqueue()
				pr := core.juc_park(ch, mut ctx.thread, deadline)
				if pr != .wake {
					st.queue.remove(token)
				}
			}
		})
		ms << core.jdk_method('tryLock', '()Z', fn [write] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut view := vm.rw_view_for(ctx.receiver, core.null_ref, write)
			mut st := vm.rrwl_state_for(view.lock_ref)
			ok := if write {
				rrwl_write_lock(mut st, mut ctx.thread)
			} else {
				rrwl_read_lock(mut st, mut ctx.thread)
			}
			return core.bool_value(ok)
		})
		ms << core.jdk_method('tryLock', '(JLjava/util/concurrent/TimeUnit;)Z', fn [write] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut view := vm.rw_view_for(ctx.receiver, core.null_ref, write)
			mut st := vm.rrwl_state_for(view.lock_ref)
			ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
			deadline := core.juc_deadline(ms)
			for {
				ok := if write {
					rrwl_write_lock(mut st, mut ctx.thread)
				} else {
					rrwl_read_lock(mut st, mut ctx.thread)
				}
				if ok {
					return core.bool_value(true)
				}
				ch, token := st.queue.enqueue()
				pr := core.juc_park(ch, mut ctx.thread, deadline)
				if pr == .wake {
					continue
				}
				st.queue.remove(token)
				return core.bool_value(false)
			}
		})
		ms << core.jdk_method('unlock', '()V', fn [write] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut view := vm.rw_view_for(ctx.receiver, core.null_ref, write)
			mut st := vm.rrwl_state_for(view.lock_ref)
			st.mu.lock()
			if write {
				if st.w_owner != ctx.thread.id {
					st.mu.unlock()
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalMonitorStateException', 'unlock without write lock')
				}
				st.w_count--
				if st.w_count == 0 {
					st.w_owner = 0
				}
			} else {
				c := st.readers[ctx.thread.id] or { u32(0) }
				if c == 0 {
					st.mu.unlock()
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalMonitorStateException', 'unlock without read lock')
				}
				if c == 1 {
					st.readers.delete(ctx.thread.id)
				} else {
					st.readers[ctx.thread.id] = c - 1
				}
			}
			st.mu.unlock()
			st.queue.wake_all()
			return core.void_value()
		})
		ms << core.jdk_method('newCondition', '()Ljava/util/concurrent/locks/Condition;', fn [write] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			if !write {
				return vm.throw_java(mut ctx.thread, 'java/lang/UnsupportedOperationException', 'read locks do not support conditions')
			}
			mut view := vm.rw_view_for(ctx.receiver, core.null_ref, write)
			ref := vm.alloc_instance('java/util/concurrent/locks/Condition', 0)!
			_ = vm.cond_state_for(ref, view.lock_ref)
			return core.reference_value(ref)
		})
		return ms
	}
	vm.register_jdk_class(
		name:    'java/util/concurrent/locks/ReentrantReadWriteLock$ReadLock'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/locks/Lock']
		methods: view_lock_methods(false)
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/locks/ReentrantReadWriteLock$WriteLock'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/locks/Lock']
		methods: view_lock_methods(true)
	)
}

pub fn register_juc_synchronizers(mut vm core.Vm) ! {
	register_semaphore(mut vm)
	register_cyclic_barrier(mut vm)
	register_exchanger(mut vm)
	register_rrwl(mut vm)
}
