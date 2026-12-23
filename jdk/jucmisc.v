module jdk

import vjvm.core

// Concurrent collections (CopyOnWriteArrayList/Set, ConcurrentLinkedQueue/
// Deque — mutex-guarded, not lock-free: documented divergence), adders,
// atomic arrays, field updaters, markable/stamped references, and
// ThreadLocalRandom.

// --------------------------------------------------------------------------
// CopyOnWriteArrayList / CopyOnWriteArraySet
// --------------------------------------------------------------------------

fn cow_items(mut vm core.Vm, recv core.ObjectRef) []core.JavaValue {
	o := vm.heap(recv) or { return []core.JavaValue{} }
	return o.jlist or { []core.JavaValue{} }
}

fn register_cow(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/CopyOnWriteArrayList'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/List']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jlist = []core.JavaValue{}
				_ = vm.cow_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/util/Collection;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jlist = []core.JavaValue{}
				_ = vm.cow_state_for(ctx.receiver)
				if !core.is_null(args[0]) {
					co := vm.heap(args[0].ref)!
					src := co.jlist or { []core.JavaValue{} }
					o.jlist = src.clone()
				}
				return core.void_value()
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(cow_items(mut vm, ctx.receiver).len)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(cow_items(mut vm, ctx.receiver).len == 0)
			}),
			core.jdk_method('get', '(I)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				items := cow_items(mut vm, ctx.receiver)
				i := int(args[0].i)
				if i < 0 || i >= items.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'index ${i}, length ${items.len}')
				}
				return items[i]
			}),
			core.jdk_method('set', '(ILjava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				i := int(args[0].i)
				if i < 0 || i >= items.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'index ${i}, length ${items.len}')
				}
				st.mu.lock()
				old := items[i]
				items[i] = args[1]
				o.jlist = items
				st.mu.unlock()
				return old
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				items << args[0]
				o.jlist = items
				st.mu.unlock()
				return core.bool_value(true)
			}),
			core.jdk_method('add', '(ILjava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				i := int(args[0].i)
				if i < 0 || i > items.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'index ${i}, length ${items.len}')
				}
				st.mu.lock()
				items.insert(i, args[1])
				o.jlist = items
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('remove', '(I)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				i := int(args[0].i)
				if i < 0 || i >= items.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'index ${i}, length ${items.len}')
				}
				st.mu.lock()
				old := items[i]
				items.delete(i)
				o.jlist = items
				st.mu.unlock()
				return old
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				for i, e in items {
					if !core.is_null(args[0]) && e.ref.id == args[0].ref.id {
						items.delete(i)
						o.jlist = items
						return core.bool_value(true)
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				for e in cow_items(mut vm, ctx.receiver) {
					if e.ref.id == args[0].ref.id {
						return core.bool_value(true)
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('indexOf', '(Ljava/lang/Object;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.int_value(-1)
				}
				for i, e in cow_items(mut vm, ctx.receiver) {
					if e.ref.id == args[0].ref.id {
						return core.int_value(i)
					}
				}
				return core.int_value(-1)
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				st.mu.lock()
				o.jlist = []core.JavaValue{}
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				ao.jlist = cow_items(mut vm, ctx.receiver).clone()
				return vm.invoke_instance_by_name('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', arr, [], mut ctx.thread)!
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				ao.jlist = cow_items(mut vm, ctx.receiver).clone()
				return vm.invoke_instance_by_name('java/util/ArrayList', 'toString', '()Ljava/lang/String;', arr, [], mut ctx.thread)!
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/CopyOnWriteArraySet'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Set']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jlist = []core.JavaValue{}
				_ = vm.cow_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if !core.is_null(args[0]) {
					for e in items {
						if e.ref.id == args[0].ref.id {
							return core.bool_value(false)
						}
					}
				}
				items << args[0]
				o.jlist = items
				return core.bool_value(true)
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				for i, e in items {
					if !core.is_null(args[0]) && e.ref.id == args[0].ref.id {
						items.delete(i)
						o.jlist = items
						return core.bool_value(true)
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				for e in cow_items(mut vm, ctx.receiver) {
					if e.ref.id == args[0].ref.id {
						return core.bool_value(true)
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(cow_items(mut vm, ctx.receiver).len)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(cow_items(mut vm, ctx.receiver).len == 0)
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				ao.jlist = cow_items(mut vm, ctx.receiver).clone()
				return vm.invoke_instance_by_name('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', arr, [], mut ctx.thread)!
			}),
		]
	)
}

// --------------------------------------------------------------------------
// ConcurrentLinkedQueue / ConcurrentLinkedDeque
// --------------------------------------------------------------------------

fn register_clq(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/ConcurrentLinkedQueue'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Queue']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.jlist = []core.JavaValue{}
				_ = vm.cow_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('offer', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				items << args[0]
				o.jlist = items
				st.mu.unlock()
				return core.bool_value(true)
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(vm.invoke_virtual_dispatch(ctx.receiver, 'java/util/concurrent/ConcurrentLinkedQueue', none, 'offer', '(Ljava/lang/Object;)Z', args, mut ctx.thread) or { return err }.i != 0)
			}),
			core.jdk_method('poll', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cow_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if items.len == 0 {
					return core.null_value()
				}
				v := items[0]
				items.delete(0)
				o.jlist = items
				return v
			}),
			core.jdk_method('peek', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				items := o.jlist or { []core.JavaValue{} }
				if items.len == 0 {
					return core.null_value()
				}
				return items[0]
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(cow_items(mut vm, ctx.receiver).len)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(cow_items(mut vm, ctx.receiver).len == 0)
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				ao.jlist = cow_items(mut vm, ctx.receiver).clone()
				return vm.invoke_instance_by_name('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', arr, [], mut ctx.thread)!
			}),
		]
	)
}

// --------------------------------------------------------------------------
// adders
// --------------------------------------------------------------------------

fn register_adders(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/util/function/LongBinaryOperator', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/function/DoubleBinaryOperator', []string{}))
	// LongAdder: sum()/sumThenReset not needed; longValue etc read base
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/LongAdder'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				return core.void_value()
			}),
			core.jdk_method('add', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				st.ival += args[0].i
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('increment', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				st.ival++
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('decrement', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				st.ival--
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('sum', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.long_value(st.ival)
			}),
			core.jdk_method('reset', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				st.ival = 0
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('longValue', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.invoke('java/util/concurrent/atomic/LongAdder', 'sum', '()J', []) or { return err }
			}),
			core.jdk_method('intValue', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				r := vm.invoke('java/util/concurrent/atomic/LongAdder', 'sum', '()J', []) or { return err }
				return core.int_value(int(r.i))
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				r := vm.invoke('java/util/concurrent/atomic/LongAdder', 'sum', '()J', []) or { return err }
				return vm.new_java_string(core.string_to_units('${r.i}'))!
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/DoubleAdder'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				return core.void_value()
			}),
			core.jdk_method('add', '(D)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				st.dval += args[0].f
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('sum', '()D', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.double_value(st.dval)
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/LongAccumulator'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(Ljava/util/function/LongBinaryOperator;J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = vm.add_state_for(ctx.receiver, args[1].i, 0.0, args[0].ref, args[1])
				return core.void_value()
			}),
			core.jdk_method('accumulate', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				cur := core.long_value(st.ival)
				st.mu.unlock()
				out := vm.invoke_virtual_dispatch(st.lam, 'java/util/function/LongBinaryOperator', none, 'applyAsLong', '(JJ)J', [cur, args[0]], mut ctx.thread)!
				st.mu.lock()
				st.ival = out.i
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('get', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.long_value(st.ival)
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/DoubleAccumulator'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(Ljava/util/function/DoubleBinaryOperator;D)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = vm.add_state_for(ctx.receiver, 0, args[1].f, args[0].ref, args[1])
				return core.void_value()
			}),
			core.jdk_method('accumulate', '(D)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				cur := core.double_value(st.dval)
				st.mu.unlock()
				out := vm.invoke_virtual_dispatch(st.lam, 'java/util/function/DoubleBinaryOperator', none, 'applyAsDouble', '(DD)D', [cur, args[0]], mut ctx.thread)!
				st.mu.lock()
				st.dval = out.f
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('get', '()D', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.add_state_for(ctx.receiver, 0, 0.0, core.null_ref, core.int_value(0))
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.double_value(st.dval)
			}),
		]
	)
}

// --------------------------------------------------------------------------
// atomic field updaters + markable/stamped references
// --------------------------------------------------------------------------

fn register_updaters(mut vm core.Vm) {
	for spec in [['java/util/concurrent/atomic/AtomicIntegerFieldUpdater', 'I'],
		['java/util/concurrent/atomic/AtomicLongFieldUpdater', 'J'],
		['java/util/concurrent/atomic/AtomicReferenceFieldUpdater', 'Ljava/lang/Object;']] {
		cls := spec[0]
		vdesc := spec[1]
		vm.register_jdk_class(
			name:    cls
			super_c: 'java/lang/Object'
			methods: [
				core.jdk_method('newUpdater', '(Ljava/lang/Class;Ljava/lang/String;)Ljava/util/concurrent/atomic/AtomicIntegerFieldUpdater;', fn [cls, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return upd_new(mut vm, ctx, cls, args[0], args[1], vdesc)
				}),
				core.jdk_method('newUpdater', '(Ljava/lang/Class;Ljava/lang/Class;Ljava/lang/String;)Ljava/util/concurrent/atomic/AtomicReferenceFieldUpdater;', fn [cls, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return upd_new(mut vm, ctx, cls, args[0], args[2], vdesc)
				}),
			]
		)
	}
}

// register_marked_stamped adds AtomicMarkableReference and
// AtomicStampedReference (value + flag/stamp slots, CAS under juc_sync).
fn register_marked_stamped(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/AtomicMarkableReference'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('value', 'Ljava/lang/Object;'), core.jdk_field('mark', 'Z')]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/Object;Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicMarkableReference')!
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				vm.set_inst_slot(rc, ctx.receiver, 'mark:Z', args[1])!
				return core.void_value()
			}),
			core.jdk_method('getReference', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicMarkableReference')!
				return vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
			}),
			core.jdk_method('isMarked', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicMarkableReference')!
				return vm.inst_slot(rc, ctx.receiver, 'mark:Z') or { core.bool_value(false) }
			}),
			core.jdk_method('compareAndSet', '(Ljava/lang/Object;Ljava/lang/Object;ZZ)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicMarkableReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				cur := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
				mk := vm.inst_slot(rc, ctx.receiver, 'mark:Z') or { core.bool_value(false) }
				if cur.ref.id == args[0].ref.id && mk.i == args[2].i {
					vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[1])!
					vm.set_inst_slot(rc, ctx.receiver, 'mark:Z', args[3])!
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('set', '(Ljava/lang/Object;Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicMarkableReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				vm.set_inst_slot(rc, ctx.receiver, 'mark:Z', args[1])!
				return core.void_value()
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/AtomicStampedReference'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('value', 'Ljava/lang/Object;'), core.jdk_field('stamp', 'I')]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/Object;I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicStampedReference')!
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				vm.set_inst_slot(rc, ctx.receiver, 'stamp:I', args[1])!
				return core.void_value()
			}),
			core.jdk_method('getReference', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicStampedReference')!
				return vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
			}),
			core.jdk_method('getStamp', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicStampedReference')!
				return vm.inst_slot(rc, ctx.receiver, 'stamp:I') or { core.int_value(0) }
			}),
			core.jdk_method('compareAndSet', '(Ljava/lang/Object;Ljava/lang/Object;II)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicStampedReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				cur := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
				st := vm.inst_slot(rc, ctx.receiver, 'stamp:I') or { core.int_value(0) }
				if cur.ref.id == args[0].ref.id && st.i == args[2].i {
					vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[1])!
					vm.set_inst_slot(rc, ctx.receiver, 'stamp:I', args[3])!
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
			core.jdk_method('set', '(Ljava/lang/Object;I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicStampedReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				vm.set_inst_slot(rc, ctx.receiver, 'stamp:I', args[1])!
				return core.void_value()
			}),
		]
	)
}

// upd_new resolves the target class + field name into an updater state and
// returns a fresh updater instance.
fn upd_new(mut vm core.Vm, ctx &core.NativeContext, cls string, cls_arg core.JavaValue, name_arg core.JavaValue, vdesc string) !core.JavaValue {
	co := vm.heap(cls_arg.ref)!
	tcls := co.mirror_of
	rc := vm.resolve_class(tcls)!
	name := vm.string_of(name_arg) or { '' }
	mut key := ''
	for f in rc.class.fields {
		if f.name == name {
			key = '${name}:${f.descriptor}'
			break
		}
	}
	if key == '' {
		return vm.throw_java(mut ctx.thread, 'java/lang/RuntimeException', 'no field ${name} in ${tcls}')
	}
	ref := vm.alloc_instance(cls, 0)!
	_ = vm.upd_state_for(ref, tcls, key, vdesc)
	return core.reference_value(ref)
}

// upd_key_of reads the stored field key of an updater instance.
fn upd_key_of(mut vm core.Vm, ctx &core.NativeContext, updater core.ObjectRef) !string {
	st := vm.upd_state_for(updater, '', '', '')
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.key == '' {
		return vm.throw_java(mut ctx.thread, 'java/lang/RuntimeException', 'uninitialized updater')
	}
	return st.key
}

// updater operations dispatch on the instance's stored key
fn register_updater_ops(mut vm core.Vm) {
	for spec in [['java/util/concurrent/atomic/AtomicIntegerFieldUpdater', 'I'],
		['java/util/concurrent/atomic/AtomicLongFieldUpdater', 'J'],
		['java/util/concurrent/atomic/AtomicReferenceFieldUpdater', 'Ljava/lang/Object;']] {
		cls := spec[0]
		vdesc := spec[1]
		vm.register_native(cls, 'get', '(Ljava/lang/Object;)${vdesc}', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			return vm.inst_slot(rc, args[0].ref, key) or { return core.int_value(0) }
		})
		vm.register_native(cls, 'set', '(Ljava/lang/Object;${vdesc})V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			vm.inner.juc_sync.lock()
			defer {
				vm.inner.juc_sync.unlock()
			}
			vm.set_inst_slot(rc, args[0].ref, key, args[1])!
			return core.void_value()
		})
		vm.register_native(cls, 'lazySet', '(Ljava/lang/Object;${vdesc})V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			vm.inner.juc_sync.lock()
			defer {
				vm.inner.juc_sync.unlock()
			}
			vm.set_inst_slot(rc, args[0].ref, key, args[1])!
			return core.void_value()
		})
		vm.register_native(cls, 'compareAndSet', '(Ljava/lang/Object;${vdesc}${vdesc})Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			vm.inner.juc_sync.lock()
			defer {
				vm.inner.juc_sync.unlock()
			}
			cur := vm.inst_slot(rc, args[0].ref, key) or { return core.int_value(0) }
			matched := (!core.is_null(args[1]) && cur.ref.id == args[1].ref.id) || cur.i == args[1].i
			if matched {
				vm.set_inst_slot(rc, args[0].ref, key, args[2])!
				return core.bool_value(true)
			}
			return core.bool_value(false)
		})
		vm.register_native(cls, 'getAndSet', '(Ljava/lang/Object;${vdesc})${vdesc}', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			vm.inner.juc_sync.lock()
			defer {
				vm.inner.juc_sync.unlock()
			}
			old := vm.inst_slot(rc, args[0].ref, key) or { return core.int_value(0) }
			vm.set_inst_slot(rc, args[0].ref, key, args[1])!
			return old
		})
		vm.register_native(cls, 'incrementAndGet', '(Ljava/lang/Object;)${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			vm.inner.juc_sync.lock()
			defer {
				vm.inner.juc_sync.unlock()
			}
			old := vm.inst_slot(rc, args[0].ref, key) or { return core.int_value(0) }
			vm.set_inst_slot(rc, args[0].ref, key, atomic_val_for(vdesc, old.i + 1))!
			return atomic_val_for(vdesc, old.i + 1)
		})
		vm.register_native(cls, 'decrementAndGet', '(Ljava/lang/Object;)${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			key := upd_key_of(mut vm, ctx, ctx.receiver)!
			mut o := vm.heap(args[0].ref)!
			rc := vm.resolve_class(o.class_name)!
			vm.inner.juc_sync.lock()
			defer {
				vm.inner.juc_sync.unlock()
			}
			old := vm.inst_slot(rc, args[0].ref, key) or { return core.int_value(0) }
			vm.set_inst_slot(rc, args[0].ref, key, atomic_val_for(vdesc, old.i - 1))!
			return atomic_val_for(vdesc, old.i - 1)
		})
	}
}

// --------------------------------------------------------------------------
// ThreadLocalRandom (per-thread xoshiro; fixtures assert ranges, not values)
// --------------------------------------------------------------------------

fn tlr_next(mut ts &core.ThreadState) i64 {
	mut x := ts.tlr_seed or { i64(0x9E3779B97F4A7C15) }
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	ts.tlr_seed = x
	return x
}

fn register_tlr(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/ThreadLocalRandom'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('current', '()Ljava/util/concurrent/ThreadLocalRandom;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/ThreadLocalRandom', 0)!
				return core.reference_value(ref)
			}),
			core.jdk_method('nextInt', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(int(tlr_next(mut ctx.thread) >> 32))
			}),
			core.jdk_method('nextInt', '(I)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				b := args[0].i
				if b <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'bound must be positive')
				}
				// unsigned 31-bit take, like Java's BAD_SCALE-free path
				bits := u64(tlr_next(mut ctx.thread)) >> 33
				return core.int_value(int(i64(bits) * b >> 31))
			}),
			core.jdk_method('nextInt', '(II)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				lo := args[0].i
				hi := args[1].i
				if lo >= hi {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'origin >= bound')
				}
				bits := u64(tlr_next(mut ctx.thread)) >> 33
				return core.int_value(int(lo + (i64(bits) * (hi - lo) >> 31)))
			}),
			core.jdk_method('nextLong', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.long_value(tlr_next(mut ctx.thread))
			}),
			core.jdk_method('nextBoolean', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(tlr_next(mut ctx.thread) < 0)
			}),
			core.jdk_method('nextDouble', '()D', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				bits := u64(tlr_next(mut ctx.thread)) >> 11
				return core.double_value(f64(bits) / f64(u64(1) << 53))
			}),
		]
	)
}

fn register_atomic_arrays(mut vm core.Vm) {
	for spec in [['java/util/concurrent/atomic/AtomicIntegerArray', 'I'],
		['java/util/concurrent/atomic/AtomicLongArray', 'J']] {
		cls := spec[0]
		vdesc := spec[1]
		vm.register_jdk_class(
			name:    cls
			super_c: 'java/lang/Object'
			methods: [
				core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					if args[0].i < 0 {
						return vm.throw_java(mut ctx.thread, 'java/lang/NegativeArraySizeException', '${args[0].i}')
					}
					_ = vm.aia_state_for(ctx.receiver, int(args[0].i))
					return core.void_value()
				}),
				core.jdk_method('length', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					return core.int_value(st.items.len)
				}),
				core.jdk_method('get', '(I)${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					return atomic_val_for(vdesc, st.items[int(args[0].i)])
				}),
				core.jdk_method('set', '(I${vdesc})V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					st.items[int(args[0].i)] = args[1].i
					return core.void_value()
				}),
				core.jdk_method('getAndSet', '(I${vdesc})${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					old := st.items[int(args[0].i)]
					st.items[int(args[0].i)] = args[1].i
					return atomic_val_for(vdesc, old)
				}),
				core.jdk_method('compareAndSet', '(I${vdesc}${vdesc})Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					i := int(args[0].i)
					if st.items[i] == args[1].i {
						st.items[i] = args[2].i
						return core.bool_value(true)
					}
					return core.bool_value(false)
				}),
				core.jdk_method('incrementAndGet', '(I)${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					st.items[int(args[0].i)]++
					return atomic_val_for(vdesc, st.items[int(args[0].i)])
				}),
				core.jdk_method('getAndIncrement', '(I)${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					old := st.items[int(args[0].i)]
					st.items[int(args[0].i)]++
					return atomic_val_for(vdesc, old)
				}),
				core.jdk_method('addAndGet', '(I${vdesc})${vdesc}', fn [vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					mut st := vm.aia_state_for(ctx.receiver, 0)
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					st.items[int(args[0].i)] += args[1].i
					return atomic_val_for(vdesc, st.items[int(args[0].i)])
				}),
			]
		)
	}
	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/AtomicReferenceArray'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/NegativeArraySizeException', '${args[0].i}')
				}
				_ = vm.ara_state_for(ctx.receiver, int(args[0].i))
				return core.void_value()
			}),
			core.jdk_method('length', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.ara_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.int_value(st.items.len)
			}),
			core.jdk_method('get', '(I)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.ara_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return st.items[int(args[0].i)]
			}),
			core.jdk_method('set', '(ILjava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.ara_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				st.items[int(args[0].i)] = args[1]
				return core.void_value()
			}),
			core.jdk_method('compareAndSet', '(ILjava/lang/Object;Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.ara_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				i := int(args[0].i)
				cur := st.items[i]
				if cur.ref.id == args[1].ref.id {
					st.items[i] = args[2]
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
		]
	)
}

pub fn register_juc_misc(mut vm core.Vm) ! {
	register_cow(mut vm)
	register_clq(mut vm)
	register_adders(mut vm)
	register_updaters(mut vm)
	register_updater_ops(mut vm)
	register_marked_stamped(mut vm)
	register_atomic_arrays(mut vm)
	register_tlr(mut vm)
}
