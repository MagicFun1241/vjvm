module jdk

import vjvm.core

// ForkJoinPool with work-stealing (core/fj.v engine): worker deques
// (owner-LIFO / thief-FIFO), submission queue, join helping, common pool.

fn fj_kind_of(mut vm core.Vm, task core.ObjectRef) int {
	o := vm.heap(task) or { return 0 }
	rc := vm.resolve_class(o.class_name) or { return 0 }
	if vm.rc_is_instance(rc, 'java/util/concurrent/RecursiveTask') {
		return 1
	}
	if vm.rc_is_instance(rc, 'java/util/concurrent/RecursiveAction') {
		return 0
	}
	if vm.rc_is_instance(rc, 'java/util/concurrent/Callable') {
		return 2
	}
	return 3
}

fn register_fork_join(mut vm core.Vm) {
	// abstract task bases (compute() is abstract; synth classes need no body)
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/ForkJoinPool$ForkJoinWorkerThreadFactory', []string{}))
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/AbstractExecutorService', 'java/lang/Object'))
	vm.register_jdk_class(
		name:    'java/util/concurrent/ForkJoinTask'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('fork', '()Ljava/util/concurrent/ForkJoinTask;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				kind := fj_kind_of(mut vm, ctx.receiver)
				vm.fj_fork(ctx.receiver, mut ctx.thread, kind)
				return core.reference_value(ctx.receiver)
			}),
			core.jdk_method('join', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.fj_join(ctx.receiver, mut ctx.thread)!
			}),
			core.jdk_method('invoke', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				// run inline on the caller, then complete
				vm.fj_execute(ctx.receiver, mut ctx.thread)
				return vm.fj_join(ctx.receiver, mut ctx.thread)!
			}),
			core.jdk_method('get', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.fj_join(ctx.receiver, mut ctx.thread)!
			}),
			core.jdk_method('getRawResult', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.fj_task_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.done && st.ok {
					return st.result
				}
				return core.null_value()
			}),
			core.jdk_method('setRawResult', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.fj_task_for(ctx.receiver, 0)
				st.mu.lock()
				st.result = args[0]
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('cancel', '(Z)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.fj_task_for(ctx.receiver, 0)
				st.mu.lock()
				if st.done {
					was := st.cancelled
					st.mu.unlock()
					return core.bool_value(was)
				}
				st.done = true
				st.cancelled = true
				st.mu.unlock()
				st.done_q.wake_all()
				return core.bool_value(true)
			}),
			core.jdk_method('isDone', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.fj_task_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.done)
			}),
			core.jdk_method('isCancelled', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.fj_task_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.cancelled)
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/RecursiveTask'
		super_c: 'java/util/concurrent/ForkJoinTask'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.fj_task_for(ctx.receiver, 1)
				return core.void_value()
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/RecursiveAction'
		super_c: 'java/util/concurrent/ForkJoinTask'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.fj_task_for(ctx.receiver, 0)
				return core.void_value()
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/ForkJoinWorkerThread'
		super_c: 'java/lang/Thread'
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/ForkJoinPool'
		super_c: 'java/util/concurrent/AbstractExecutorService'
		ifaces:  ['java/util/concurrent/Executor', 'java/util/concurrent/ExecutorService']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.fj_pool_for(ctx.receiver, 4)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut n := int(args[0].i)
				if n <= 0 {
					n = 4
				}
				_ = vm.fj_pool_for(ctx.receiver, n)
				return core.void_value()
			}),
			core.jdk_method('commonPool', '()Ljava/util/concurrent/ForkJoinPool;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.fj_common_pool_ref())
			}),
			core.jdk_method('getCommonPoolParallelism', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				common := vm.fj_common_pool_ref()
				p := vm.fj_pool_for(common, 0)
				return core.int_value(p.parallelism)
			}),
			core.jdk_method('getParallelism', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := vm.fj_pool_for(ctx.receiver, 0)
				return core.int_value(p.parallelism)
			}),
			core.jdk_method('submit', '(Ljava/util/concurrent/Callable;)Ljava/util/concurrent/ForkJoinTask;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ForkJoinTask', 0)!
				_ = vm.fj_task_for(ref, 2)
				mut st := vm.fj_task_for(ref, 2)
				st.mu.lock()
				st.callable = args[0].ref
				st.mu.unlock()
				vm.fj_submit(ctx.receiver, ref, mut ctx.thread, 2) or { return err }
				return core.reference_value(ref)
			}),
			core.jdk_method('submit', '(Ljava/lang/Runnable;)Ljava/util/concurrent/ForkJoinTask;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ForkJoinTask', 0)!
				_ = vm.fj_task_for(ref, 3)
				mut st := vm.fj_task_for(ref, 3)
				st.mu.lock()
				st.runnable = args[0].ref
				st.mu.unlock()
				vm.fj_submit(ctx.receiver, ref, mut ctx.thread, 3) or { return err }
				return core.reference_value(ref)
			}),
			core.jdk_method('execute', '(Ljava/lang/Runnable;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.fj_submit(ctx.receiver, args[0].ref, mut ctx.thread, 3) or { return err }
				return core.void_value()
			}),
			core.jdk_method('submit', '(Ljava/util/concurrent/ForkJoinTask;)Ljava/util/concurrent/ForkJoinTask;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				kind := fj_kind_of(mut vm, args[0].ref)
				vm.fj_submit(ctx.receiver, args[0].ref, mut ctx.thread, kind) or { return err }
				return core.reference_value(args[0].ref)
			}),
			core.jdk_method('invoke', '(Ljava/util/concurrent/ForkJoinTask;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.fj_execute(args[0].ref, mut ctx.thread)
				return vm.fj_join(args[0].ref, mut ctx.thread)!
			}),
			core.jdk_method('shutdown', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.fj_shutdown(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('isShutdown', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := vm.fj_pool_for(ctx.receiver, 0)
				p.mu.lock()
				defer {
					p.mu.unlock()
				}
				return core.bool_value(p.shutdown)
			}),
			core.jdk_method('isTerminated', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := vm.fj_pool_for(ctx.receiver, 0)
				p.mu.lock()
				defer {
					p.mu.unlock()
				}
				return core.bool_value(p.termin)
			}),
			core.jdk_method('awaitTermination', '(JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				p := vm.fj_pool_for(ctx.receiver, 0)
				deadline := core.juc_deadline(ms)
				for {
					p.mu.lock()
					if p.termin {
						p.mu.unlock()
						return core.bool_value(true)
					}
					p.mu.unlock()
					ch, token := p.term_q.enqueue()
					pr := core.juc_park(ch, mut ctx.thread, deadline)
					if pr == .wake {
						continue
					}
					p.mu.lock()
					p.term_q.remove(token)
					done := p.termin
					p.mu.unlock()
					return core.bool_value(done)
				}
			}),
		]
	)
}

pub fn register_forkjoin(mut vm core.Vm) ! {
	register_fork_join(mut vm)
}
