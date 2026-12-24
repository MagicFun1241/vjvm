module jdk

import vjvm.core

// java.lang.Thread natives.

pub fn register_thread(mut vm core.Vm) ! {
	vm.register_jdk_class(
		name:    'java/lang/Thread'
		super_c: 'java/lang/Object'
		ifaces:  ['java/lang/Runnable']
		fields:  [core.jdk_field('name', 'Ljava/lang/String;')]
	)
	register_thread_natives(mut vm)!
}

// java.lang.Thread natives.

fn register_thread_natives(mut vm core.Vm) ! {
	vm.register_jdk_class(
		name:       'java/lang/Thread$State'
		super_c:    'java/lang/Enum'
		enum_names: ['NEW', 'RUNNABLE', 'BLOCKED', 'WAITING', 'TIMED_WAITING', 'TERMINATED']
	)
	vm.register_native('java/lang/Thread', 'getState', '()Ljava/lang/Thread$State;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			ts := vm.thread_state_of_mut(ctx.receiver) or {
				return vm.get_static('java/lang/Thread$State', 'NEW')
			}
			mut name := 'RUNNABLE'
			if ts.terminated {
				name = 'TERMINATED'
			} else if !ts.started {
				name = 'NEW'
			} else if ts.waiting {
				name = 'WAITING'
			}
			return vm.get_static('java/lang/Thread$State', name)
		})
	vm.register_native('java/lang/Thread', 'onSpinWait', '()V',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.void_value()
		})
	vm.register_jdk_class(
		name:    'java/lang/Thread'
		methods: [
			core.jdk_method('currentThread', '()Ljava/lang/Thread;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.reference_value(ctx.thread.thread_ref)
			}),
		]
	)

	thread_init_descs := ['()V', '(Ljava/lang/Runnable;)V', '(Ljava/lang/Runnable;Ljava/lang/String;)V',
		'(Ljava/lang/String;)V', '(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;)V',
		'(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;Ljava/lang/String;J)V']
	for d in thread_init_descs {
		vm.register_native('java/lang/Thread', '<init>', d, fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut ts := ?&core.ThreadState(none)
			if existing := vm.thread_state_of_mut(ctx.receiver) {
				ts = existing
			} else {
				created := vm.new_thread_state(ctx.receiver) or { return err }
				ts = created
			}
			if mut state := ts {
				for a in args {
					if !core.is_null(a) {
						ao := vm.heap(a.ref) or { continue }
						if ao.kind == .instance {
							// any Runnable implementor (lambdas, FutureTask,
							// user classes), not just receivers literally
							// named java/lang/Runnable
							rc := vm.resolve_class(ao.class_name) or { continue }
							if vm.rc_is_instance(rc, 'java/lang/Runnable') {
								state.runnable = a.ref
							}
						}
					}
				}
			}
			return core.void_value()
		})
	}
	vm.register_jdk_class(
		name:    'java/lang/Thread'
		methods: [
			core.jdk_method('start', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					vm.thread_start(mut ts) or { return err }
				}
				return core.void_value()
			}),
			core.jdk_method('run', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					if ts.runnable.id != 0 {
						o := vm.heap(ts.runnable)!
						vm.invoke_instance_by_name(o.class_name, 'run', '()V', ts.runnable, [], mut ctx.thread)!
						return core.void_value()
					}
				}
				return core.void_value()
			}),
			core.jdk_method('sleep', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.thread_sleep(mut ctx.thread, args[0].i) or { return err }
				return core.void_value()
			}),
			core.jdk_method('join', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.thread_join(mut ctx.thread, ctx.receiver, -1) or { return err }
				return core.void_value()
			}),
			core.jdk_method('join', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.thread_join(mut ctx.thread, ctx.receiver, args[0].i) or { return err }
				return core.void_value()
			}),
			core.jdk_method('isAlive', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					return core.bool_value(ts.started && !ts.terminated)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('interrupt', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					vm.thread_interrupt(mut ts)
				}
				return core.void_value()
			}),
			core.jdk_method('isInterrupted', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					return core.bool_value(ts.interrupt_flag)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('getName', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Thread')!
				v := vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return core.null_value() }
				if !core.is_null(v) {
					return v
				}
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units('Thread-${ctx.receiver.id}'))!)
			}),
			core.jdk_method('setName', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Thread')!
				vm.set_inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;', args[0])!
				return core.void_value()
			}),
			core.jdk_method('getId', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					return core.long_value(i64(ts.id))
				}
				return core.long_value(i64(ctx.receiver.id))
			}),
			core.jdk_method('setDaemon', '(Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					ts.daemon = args[0].i != 0
				}
				return core.void_value()
			}),
			core.jdk_method('isDaemon', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					return core.bool_value(ts.daemon)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('yield', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('setPriority', '(I)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('setContextClassLoader', '(Ljava/lang/ClassLoader;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					ts.context_loader = if core.is_null(args[0]) { core.null_ref } else { args[0].ref }
				}
				return core.void_value()
			}),
			core.jdk_method('getContextClassLoader', '()Ljava/lang/ClassLoader;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut ts := vm.thread_state_of_mut(ctx.receiver) {
					if ts.context_loader.id != 0 {
						return core.reference_value(ts.context_loader)
					}
				}
				return core.null_value()
			}),
		]
	)
}

// --------------------------------------------------------------------------
// Enum
// --------------------------------------------------------------------------
