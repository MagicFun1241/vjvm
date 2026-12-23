module jdk

import vjvm.core
import time

// Executor framework: ThreadPoolExecutor over on-demand worker threads,
// ScheduledThreadPoolExecutor via detached timers, and the Executors
// factory. Divergences (documented): keep-alive reaping and
// RejectedExecutionHandler policies are not implemented; ThreadFactory is
// stored but worker creation is internal.

// tpe_submit queues a task and spawns a worker when the near-real rule
// requires it: workers < core, or the backlog grew and workers < max.
fn tpe_submit(mut vm core.Vm, recv core.ObjectRef, task core.ObjectRef, mut ts &core.ThreadState) !bool {
	mut st := vm.tpe_state_for(recv, 0, 0)
	st.mu.lock()
	if st.shutdown {
		st.mu.unlock()
		return vm.throw_java(mut ts, 'java/util/concurrent/RejectedExecutionException', 'executor shut down')
	}
	st.pending << task
	need := st.workers < st.core || (st.pending.len > 1 && st.workers < st.max)
	if need {
		st.workers++
		// NOTE: worker_refs is appended by the worker itself; the slot is
		// claimed here so shutdownNow never races a spawn
	}
	st.wqueue.wake_first()
	st.mu.unlock()
	if need {
		tpe_spawn_worker(mut vm, recv)
	}
	return true
}

// tpe_spawn_worker runs one worker loop on a detached thread with its own
// ThreadState. The worker drains the queue; on shutdown with an empty queue
// it exits and latches termination when it is the last one out.
fn tpe_spawn_worker(mut vm core.Vm, pool_ref core.ObjectRef) {
	tref := vm.alloc_instance('java/lang/Thread', 0) or { return }
	mut ts := vm.new_thread_state(tref) or { return }
	mut st := vm.tpe_state_for(pool_ref, 0, 0)
	st.mu.lock()
	st.worker_refs << tref
	st.mu.unlock()
	the_vm := vm
	pool := pool_ref
	tid := ts.id
	spawn fn [the_vm, pool, tid] () {
		mut vm := the_vm
		mut ts := vm.juc_thread_by_id(tid) or { return }
		mut st := vm.tpe_state_for(pool, 0, 0)
		for {
			st.mu.lock()
			if st.pending.len > 0 {
				t := st.pending[0]
				st.pending.delete(0)
				st.mu.unlock()
				o := vm.heap(t) or { continue }
				vm.invoke_virtual_dispatch(t, o.class_name, none, 'run', '()V', [], mut ts) or {}
				continue
			}
			if st.shutdown {
				st.workers--
				if st.workers == 0 {
					st.termin = true
					st.term_q.wake_all()
				}
				st.mu.unlock()
				vm.juc_finish_thread(tid)
				return
			}
			ch, _ := st.wqueue.enqueue()
			st.mu.unlock()
			core.juc_park(ch, mut ts, -1)
			// wake or spurious: loop re-checks (shutdown wakes everyone)
			continue
		}
	}()
}

// tpe_new_future allocates a FutureTask around a callable or runnable.
fn tpe_new_future(mut vm core.Vm, callable core.JavaValue, runnable core.JavaValue, result core.JavaValue) !core.JavaValue {
	ref := vm.alloc_instance('java/util/concurrent/FutureTask', 0)!
	mut ft := vm.ft_state_for(ref)
	ft.callable = callable.ref
	ft.runnable = runnable.ref
	ft.value = result
	_ = vm.cf_state_for(ref)
	return core.reference_value(ref)
}

fn register_executors(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/ExecutorService', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/ScheduledExecutorService', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/ScheduledFuture', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/Delayed', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/RunnableFuture', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/RunnableScheduledFuture', []string{}))
	vm.register_jdk_class(
		name:    'java/util/concurrent/ThreadFactory'
		super_c: 'java/lang/Object'
		is_iface: true
		methods: [
			core.jdk_method('newThread', '(Ljava/lang/Runnable;)Ljava/lang/Thread;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/lang/Thread', 0)!
				_ = vm.new_thread_state(ref) or { return err }
				vm.invoke('java/lang/Thread', '<init>', '(Ljava/lang/Runnable;)V', [
					core.reference_value(ref),
					args[0],
				])!
				return core.reference_value(ref)
			}),
		]
	)

	tpe_methods := fn () []core.JdkMethod {
		mut ms := []core.JdkMethod{}
		ms << core.jdk_method('execute', '(Ljava/lang/Runnable;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			_ = tpe_submit(mut vm, ctx.receiver, args[0].ref, mut ctx.thread) or { return err }
			return core.void_value()
		})
		ms << core.jdk_method('submit', '(Ljava/util/concurrent/Callable;)Ljava/util/concurrent/Future;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			f := tpe_new_future(mut vm, args[0], core.null_value(), core.null_value()) or { return err }
			_ = tpe_submit(mut vm, ctx.receiver, f.ref, mut ctx.thread) or { return err }
			return f
		})
		ms << core.jdk_method('submit', '(Ljava/lang/Runnable;)Ljava/util/concurrent/Future;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			f := tpe_new_future(mut vm, core.null_value(), args[0], core.null_value()) or { return err }
			_ = tpe_submit(mut vm, ctx.receiver, f.ref, mut ctx.thread) or { return err }
			return f
		})
		ms << core.jdk_method('submit', '(Ljava/lang/Runnable;Ljava/lang/Object;)Ljava/util/concurrent/Future;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			f := tpe_new_future(mut vm, core.null_value(), args[0], args[1]) or { return err }
			_ = tpe_submit(mut vm, ctx.receiver, f.ref, mut ctx.thread) or { return err }
			return f
		})
		ms << core.jdk_method('shutdown', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := vm.tpe_state_for(ctx.receiver, 0, 0)
			st.mu.lock()
			st.shutdown = true
			st.mu.unlock()
			st.wqueue.wake_all()
			return core.void_value()
		})
		ms << core.jdk_method('shutdownNow', '()Ljava/util/List;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := vm.tpe_state_for(ctx.receiver, 0, 0)
			st.mu.lock()
			st.shutdown = true
			mut drained := []core.JavaValue{}
			for t in st.pending {
				drained << core.reference_value(t)
			}
			st.pending = []
			workers := st.worker_refs.clone()
			st.mu.unlock()
			st.wqueue.wake_all()
			for w in workers {
				if mut ts := vm.thread_state_of_mut(w) {
					vm.thread_interrupt(mut ts)
				}
			}
			arr := vm.alloc_instance('java/util/ArrayList', 0)!
			mut ao := vm.heap(arr)!
			ao.jlist = drained
			return core.reference_value(arr)
		})
		ms << core.jdk_method('isShutdown', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := vm.tpe_state_for(ctx.receiver, 0, 0)
			st.mu.lock()
			defer {
				st.mu.unlock()
			}
			return core.bool_value(st.shutdown)
		})
		ms << core.jdk_method('isTerminated', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := vm.tpe_state_for(ctx.receiver, 0, 0)
			st.mu.lock()
			defer {
				st.mu.unlock()
			}
			return core.bool_value(st.termin)
		})
		ms << core.jdk_method('awaitTermination', '(JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
			mut st := vm.tpe_state_for(ctx.receiver, 0, 0)
			deadline := core.juc_deadline(ms)
			for {
				st.mu.lock()
				if st.termin {
					st.mu.unlock()
					return core.bool_value(true)
				}
				ch, token := st.term_q.enqueue()
				st.mu.unlock()
				pr := core.juc_park(ch, mut ctx.thread, deadline)
				if pr == .wake {
					continue
				}
				st.mu.lock()
				st.term_q.remove(token)
				done := st.termin
				st.mu.unlock()
				if done {
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}
		})
		// invokeAll: submit every callable, then block on each result
		ms << core.jdk_method('invokeAll', '(Ljava/util/Collection;)Ljava/util/List;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut futures := []core.JavaValue{}
			if !core.is_null(args[0]) {
				co := vm.heap(args[0].ref)!
				items := co.jlist or { []core.JavaValue{} }
				for c in items {
					f := tpe_new_future(mut vm, c, core.null_value(), core.null_value()) or { continue }
					_ = tpe_submit(mut vm, ctx.receiver, f.ref, mut ctx.thread) or { continue }
					futures << f
				}
			}
			for f in futures {
				vm.invoke('java/util/concurrent/FutureTask', 'get', '()Ljava/lang/Object;', [
					f,
				]) or {}
			}
			arr := vm.alloc_instance('java/util/ArrayList', 0)!
			mut ao := vm.heap(arr)!
			ao.jlist = futures
			return core.reference_value(arr)
		})
		// invokeAny: first successful result wins; failures are skipped
		ms << core.jdk_method('invokeAny', '(Ljava/util/Collection;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut futures := []core.JavaValue{}
			if !core.is_null(args[0]) {
				co := vm.heap(args[0].ref)!
				items := co.jlist or { []core.JavaValue{} }
				for c in items {
					f := tpe_new_future(mut vm, c, core.null_value(), core.null_value()) or { continue }
					_ = tpe_submit(mut vm, ctx.receiver, f.ref, mut ctx.thread) or { continue }
					futures << f
				}
			}
			mut last_err := ''
			for f in futures {
				r := vm.invoke('java/util/concurrent/FutureTask', 'get', '()Ljava/lang/Object;', [f]) or {
					last_err = '${err}'
					continue
				}
				return r
			}
			return vm.throw_java(mut ctx.thread, 'java/util/concurrent/ExecutionException', last_err)
		})
		return ms
	}
	vm.register_jdk_class(
		name:    'java/util/concurrent/ThreadPoolExecutor'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/Executor', 'java/util/concurrent/ExecutorService']
		methods: tpe_methods()
	)
	pool_ctors(mut vm, 'java/util/concurrent/ThreadPoolExecutor')
	register_scheduled_pool(mut vm)
	register_executors_factory(mut vm)
}

// pool_ctors registers the four ThreadPoolExecutor constructor overloads.
fn pool_ctors(mut vm core.Vm, cls string) {
	vm.register_jdk_class(
		name:    cls
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(IIJLjava/util/concurrent/TimeUnit;Ljava/util/concurrent/BlockingQueue;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = vm.tpe_state_for(ctx.receiver, int(args[0].i), int(args[1].i))
				return core.void_value()
			}),
			core.jdk_method('<init>', '(IIJLjava/util/concurrent/TimeUnit;Ljava/util/concurrent/BlockingQueue;Ljava/util/concurrent/ThreadFactory;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.tpe_state_for(ctx.receiver, int(args[0].i), int(args[1].i))
				if !core.is_null(args[5]) {
					st.factory = args[5].ref
				}
				return core.void_value()
			}),
			core.jdk_method('<init>', '(IIJLjava/util/concurrent/TimeUnit;Ljava/util/concurrent/BlockingQueue;Ljava/util/concurrent/ThreadFactory;Ljava/util/concurrent/RejectedExecutionHandler;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.tpe_state_for(ctx.receiver, int(args[0].i), int(args[1].i))
				if !core.is_null(args[5]) {
					st.factory = args[5].ref
				}
				return core.void_value()
			}),
		]
	)
}

// schedule_run_later arms a detached timer that runs a FutureTask after the
// delay (period <= 0: one-shot; otherwise periodic, fixed-delay style).
fn schedule_run_later(mut vm core.Vm, ft core.ObjectRef, first_ms i64, period_ms i64) {
	tref := vm.alloc_instance('java/lang/Thread', 0) or { return }
	mut ts := vm.new_thread_state(tref) or { return }
	the_vm := vm
	task := ft
	tid := ts.id
	first := first_ms
	period := period_ms
	spawn fn [the_vm, task, tid, first, period] () {
		mut vm := the_vm
		mut ts := vm.juc_thread_by_id(tid) or { return }
		if first > 0 {
			time.sleep(time.Duration(first) * time.millisecond)
		}
		for {
			o := vm.heap(task) or { break }
			vm.invoke_virtual_dispatch(task, o.class_name, none, 'run', '()V', [], mut ts) or {}
			if period <= 0 {
				break
			}
			// periodic: stop when cancelled
			fst := vm.cf_state_for(task)
			fst.mu.lock()
			done := fst.cancelled
			fst.mu.unlock()
			if done {
				break
			}
			time.sleep(time.Duration(period) * time.millisecond)
		}
		vm.juc_finish_thread(tid)
	}()
}

fn register_scheduled_pool(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/ScheduledThreadPoolExecutor'
		super_c: 'java/util/concurrent/ThreadPoolExecutor'
		ifaces:  ['java/util/concurrent/ScheduledExecutorService']
		methods: [
			core.jdk_method('schedule', '(Ljava/util/concurrent/Callable;JLjava/util/concurrent/TimeUnit;)Ljava/util/concurrent/ScheduledFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := tpe_new_future(mut vm, args[0], core.null_value(), core.null_value()) or { return err }
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				schedule_run_later(mut vm, f.ref, ms, 0)
				return f
			}),
			core.jdk_method('schedule', '(Ljava/lang/Runnable;JLjava/util/concurrent/TimeUnit;)Ljava/util/concurrent/ScheduledFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := tpe_new_future(mut vm, core.null_value(), args[0], core.null_value()) or { return err }
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				schedule_run_later(mut vm, f.ref, ms, 0)
				return f
			}),
			core.jdk_method('scheduleAtFixedRate', '(Ljava/lang/Runnable;JJLjava/util/concurrent/TimeUnit;)Ljava/util/concurrent/ScheduledFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := tpe_new_future(mut vm, core.null_value(), args[0], core.null_value()) or { return err }
				first := timeunit_to_ms(mut vm, args[1].i, args[3].ref)!
				period := timeunit_to_ms(mut vm, args[2].i, args[3].ref)!
				schedule_run_later(mut vm, f.ref, first, period)
				return f
			}),
			core.jdk_method('scheduleWithFixedDelay', '(Ljava/lang/Runnable;JJLjava/util/concurrent/TimeUnit;)Ljava/util/concurrent/ScheduledFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := tpe_new_future(mut vm, core.null_value(), args[0], core.null_value()) or { return err }
				first := timeunit_to_ms(mut vm, args[1].i, args[3].ref)!
				delay := timeunit_to_ms(mut vm, args[2].i, args[3].ref)!
				schedule_run_later(mut vm, f.ref, first, delay)
				return f
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/ScheduledThreadPoolExecutor'
		super_c: 'java/util/concurrent/ThreadPoolExecutor'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = vm.tpe_state_for(ctx.receiver, int(args[0].i), int(args[0].i))
				return core.void_value()
			}),
		]
	)
}

fn register_executors_factory(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/Executors'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('newFixedThreadPool', '(I)Ljava/util/concurrent/ExecutorService;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'nPoolSize <= 0')
				}
				ref := vm.alloc_instance('java/util/concurrent/ThreadPoolExecutor', 0)!
				_ = vm.tpe_state_for(ref, int(args[0].i), int(args[0].i))
				return core.reference_value(ref)
			}),
			core.jdk_method('newSingleThreadExecutor', '()Ljava/util/concurrent/ExecutorService;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ThreadPoolExecutor', 0)!
				_ = vm.tpe_state_for(ref, 1, 1)
				return core.reference_value(ref)
			}),
			core.jdk_method('newCachedThreadPool', '()Ljava/util/concurrent/ExecutorService;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ThreadPoolExecutor', 0)!
				_ = vm.tpe_state_for(ref, 0, 64)
				return core.reference_value(ref)
			}),
			core.jdk_method('newScheduledThreadPool', '(I)Ljava/util/concurrent/ScheduledExecutorService;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'corePoolSize <= 0')
				}
				ref := vm.alloc_instance('java/util/concurrent/ScheduledThreadPoolExecutor', 0)!
				_ = vm.tpe_state_for(ref, int(args[0].i), int(args[0].i))
				return core.reference_value(ref)
			}),
			core.jdk_method('newSingleThreadScheduledExecutor', '()Ljava/util/concurrent/ScheduledExecutorService;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ScheduledThreadPoolExecutor', 0)!
				_ = vm.tpe_state_for(ref, 1, 1)
				return core.reference_value(ref)
			}),
			core.jdk_method('newWorkStealingPool', '(I)Ljava/util/concurrent/ForkJoinPool;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ForkJoinPool', 0)!
				_ = vm.fj_pool_for(ref, int(args[0].i))
				return core.reference_value(ref)
			}),
			core.jdk_method('newWorkStealingPool', '()Ljava/util/concurrent/ForkJoinPool;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ForkJoinPool', 0)!
				_ = vm.fj_pool_for(ref, 4)
				return core.reference_value(ref)
			}),
			core.jdk_method('defaultThreadFactory', '()Ljava/util/concurrent/ThreadFactory;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ThreadFactory', 0)!
				return core.reference_value(ref)
			}),
			core.jdk_method('privilegedThreadFactory', '()Ljava/util/concurrent/ThreadFactory;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ThreadFactory', 0)!
				return core.reference_value(ref)
			}),
		]
	)
}

pub fn register_juc_executors(mut vm core.Vm) ! {
	register_executors(mut vm)
}
