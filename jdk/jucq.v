module jdk

import vjvm.core
import time

// Blocking queues and LockSupport. Linked/Array queue items live in the
// instance's jlist; blocking coordination rides on the per-object
// LBQState/SQState/PBQState wait queues. Priority queues sift with the
// collections comparator dispatch (`values_le`).

// --------------------------------------------------------------------------
// LockSupport
// --------------------------------------------------------------------------

// ls_park blocks until unpark credits a permit, the thread is interrupted
// (flag left set), or the absolute deadline (ms; -1 = never) passes.
fn ls_park(mut ts &core.ThreadState, deadline i64) {
	for {
		if ts.park_permit {
			ts.park_permit = false
			return
		}
		if ts.interrupt_flag {
			return
		}
		if deadline >= 0 && time.now().unix_milli() >= deadline {
			return
		}
		mut v := false
		ts.park_ch.try_pop(mut v) // drain stale wakes
		pr := core.juc_park(ts.park_ch, mut ts, deadline)
		if pr == .timeout {
			return
		}
		// wake or interrupt: loop re-checks permit/flag
	}
}

fn register_lock_support(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/locks/LockSupport'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('park', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ls_park(mut ctx.thread, -1)
				return core.void_value()
			}),
			core.jdk_method('park', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ls_park(mut ctx.thread, -1)
				return core.void_value()
			}),
			core.jdk_method('parkNanos', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ls_park(mut ctx.thread, core.juc_deadline(args[0].i / i64(1_000_000)))
				return core.void_value()
			}),
			core.jdk_method('parkNanos', '(Ljava/lang/Object;J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ls_park(mut ctx.thread, core.juc_deadline(args[1].i / i64(1_000_000)))
				return core.void_value()
			}),
			core.jdk_method('parkUntil', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ls_park(mut ctx.thread, args[0].i)
				return core.void_value()
			}),
			core.jdk_method('parkUntil', '(Ljava/lang/Object;J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ls_park(mut ctx.thread, args[1].i)
				return core.void_value()
			}),
			core.jdk_method('unpark', '(Ljava/lang/Thread;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.void_value()
				}
				if mut ts := vm.thread_state_of_mut(args[0].ref) {
					ts.park_permit = true
					ts.park_ch.try_push(true)
				}
				return core.void_value()
			}),
			core.jdk_method('getBlocker', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.null_value()
			}),
		]
	)
}

// --------------------------------------------------------------------------
// shared queue helpers (LinkedBlockingQueue / ArrayBlockingQueue)
// --------------------------------------------------------------------------

fn q_offer_val(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue) !bool {
	if core.is_null(v) {
		return core.VmError{ kind: .runtime, message: 'null element', offset: -1 }
	}
	mut st := vm.lbq_state_for(recv, 0)
	mut o := vm.heap(recv)!
	mut items := o.jlist or { []core.JavaValue{} }
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.cap >= 0 && items.len >= int(st.cap) {
		return false
	}
	items << v
	o.jlist = items
	st.takers.wake_first()
	return true
}

fn q_poll_val(mut vm core.Vm, recv core.ObjectRef) !core.JavaValue {
	mut st := vm.lbq_state_for(recv, 0)
	mut o := vm.heap(recv)!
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
	st.putters.wake_first()
	return v
}

// q_put_blocking inserts, parking while the queue is full. false = timeout.
fn q_put_blocking(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState, timed_ms i64) !bool {
	if core.is_null(v) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'null element')
	}
	mut st := vm.lbq_state_for(recv, 0)
	deadline := core.juc_deadline(timed_ms)
	for {
		mut o := vm.heap(recv)!
		mut items := o.jlist or { []core.JavaValue{} }
		st.mu.lock()
		if st.cap < 0 || items.len < int(st.cap) {
			items << v
			o.jlist = items
			st.takers.wake_first()
			st.mu.unlock()
			return true
		}
		ch, token := st.putters.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.putters.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'put interrupted')
		}
		return false
	}
}

// q_take_blocking removes the front item, parking while empty. null = timeout.
fn q_take_blocking(mut vm core.Vm, recv core.ObjectRef, mut ts &core.ThreadState, timed_ms i64) !core.JavaValue {
	mut st := vm.lbq_state_for(recv, 0)
	deadline := core.juc_deadline(timed_ms)
	for {
		mut o := vm.heap(recv)!
		mut items := o.jlist or { []core.JavaValue{} }
		st.mu.lock()
		if items.len > 0 {
			v := items[0]
			items.delete(0)
			o.jlist = items
			st.putters.wake_first()
			st.mu.unlock()
			return v
		}
		ch, token := st.takers.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.takers.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'take interrupted')
		}
		return core.null_value()
	}
}

fn q_size(mut vm core.Vm, recv core.ObjectRef) !int {
	mut o := vm.heap(recv)!
	mut items := o.jlist or { []core.JavaValue{} }
	return items.len
}

fn q_contains(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue) !bool {
	mut o := vm.heap(recv)!
	mut items := o.jlist or { []core.JavaValue{} }
	for e in items {
		if e.ref.id == v.ref.id {
			return true
		}
	}
	return false
}

fn q_clear(mut vm core.Vm, recv core.ObjectRef) ! {
	mut o := vm.heap(recv)!
	mut st := vm.lbq_state_for(recv, 0)
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	o.jlist = []core.JavaValue{}
	st.putters.wake_all()
	return
}

fn q_remaining_capacity(mut vm core.Vm, recv core.ObjectRef) !int {
	mut o := vm.heap(recv)!
	mut items := o.jlist or { []core.JavaValue{} }
	mut st := vm.lbq_state_for(recv, 0)
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.cap < 0 {
		return 2147483647
	}
	free := int(st.cap) - items.len
	if free < 0 {
		return 0
	}
	return free
}

// register_blocking_queue_class registers the BlockingQueue method set on a
// concrete class backed by LBQState.
fn register_blocking_queue_class(mut vm core.Vm, cls string, ifaces []string) {
	vm.register_jdk_class(
		name:    cls
		super_c: 'java/lang/Object'
		ifaces:  ifaces
		methods: [
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ok := q_offer_val(mut vm, ctx.receiver, args[0]) or { return err }
				if !ok {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalStateException', 'Queue full')
				}
				return core.bool_value(true)
			}),
			core.jdk_method('offer', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(q_offer_val(mut vm, ctx.receiver, args[0]) or { return err })
			}),
			core.jdk_method('put', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = q_put_blocking(mut vm, ctx.receiver, args[0], mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('offer', '(Ljava/lang/Object;JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				ok := q_put_blocking(mut vm, ctx.receiver, args[0], mut ctx.thread, ms)!
				return core.bool_value(ok)
			}),
			core.jdk_method('take', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return q_take_blocking(mut vm, ctx.receiver, mut ctx.thread, -1)!
			}),
			core.jdk_method('poll', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return q_poll_val(mut vm, ctx.receiver) or { return err }
			}),
			core.jdk_method('poll', '(JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				return q_take_blocking(mut vm, ctx.receiver, mut ctx.thread, ms)!
			}),
			core.jdk_method('remove', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				v := q_poll_val(mut vm, ctx.receiver) or { return err }
				if core.is_null(v) {
					return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'queue empty')
				}
				return v
			}),
			core.jdk_method('element', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut st := vm.lbq_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				mut items := o.jlist or { []core.JavaValue{} }
				if items.len == 0 {
					return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'queue empty')
				}
				return items[0]
			}),
			core.jdk_method('peek', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut st := vm.lbq_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				mut items := o.jlist or { []core.JavaValue{} }
				if items.len == 0 {
					return core.null_value()
				}
				return items[0]
			}),
			core.jdk_method('remainingCapacity', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(q_remaining_capacity(mut vm, ctx.receiver)!)
			}),
			core.jdk_method('drainTo', '(Ljava/util/Collection;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(q_drain_to_n(mut vm, ctx.receiver, args[0], 2147483647, mut ctx.thread)!)
			}),
			core.jdk_method('drainTo', '(Ljava/util/Collection;I)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(q_drain_to_n(mut vm, ctx.receiver, args[0], int(args[1].i), mut ctx.thread)!)
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(q_size(mut vm, ctx.receiver)!)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(q_size(mut vm, ctx.receiver)! == 0)
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				return core.bool_value(q_contains(mut vm, ctx.receiver, args[0]) or { return err })
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				q_clear(mut vm, ctx.receiver) or { return err }
				return core.void_value()
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				ao.jlist = items.clone()
				return vm.invoke_instance_by_name('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', arr, [], mut ctx.thread)!
			}),
		]
	)
}

// q_drain_to_n is q_drain_to with the thread passed explicitly.
fn q_drain_to_n(mut vm core.Vm, recv core.ObjectRef, target core.JavaValue, max int, mut ts &core.ThreadState) !int {
	if core.is_null(target) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'drainTo target')
	}
	mut st := vm.lbq_state_for(recv, 0)
	mut src := vm.heap(recv)!
	mut to := vm.heap(target.ref)!
	mut sitems := src.jlist or { []core.JavaValue{} }
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	mut n := 0
	for n < max && sitems.len > 0 {
		mut titems := to.jlist or { []core.JavaValue{} }
		titems << sitems[0]
		to.jlist = titems
		sitems.delete(0)
		n++
	}
	src.jlist = sitems
	if n > 0 {
		st.putters.wake_first()
	}
	return n
}

// --------------------------------------------------------------------------
// SynchronousQueue
// --------------------------------------------------------------------------

// sq_put hands a value to a waiting taker or parks. false = timeout.
fn sq_put(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState, timed_ms i64) !bool {
	if core.is_null(v) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'null element')
	}
	mut st := vm.sq_state_for(recv)
	deadline := core.juc_deadline(timed_ms)
	for {
		st.mu.lock()
		if st.waiting_take {
			st.put_val = v
			st.has_put = true
			st.waiting_take = false
			st.takers.wake_first()
			st.mu.unlock()
			return true
		}
		if st.has_put {
			// a producer is already pending; queue behind it
			ch, token := st.waiters.enqueue()
			st.mu.unlock()
			pr := core.juc_park(ch, mut ts, deadline)
			if pr != .wake {
				st.mu.lock()
				st.waiters.remove(token)
				st.mu.unlock()
				if pr == .interrupt {
					return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'put interrupted')
				}
				return false
			}
			continue
		}
		st.put_val = v
		st.has_put = true
		gen := st.put_gen
		ch := chan bool{cap: 1}
		st.cur_ch = ch
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			return true
		}
		// timeout/interrupt: retract the pending value unless already taken
		st.mu.lock()
		consumed := !st.has_put || st.put_gen != gen
		if !consumed {
			st.has_put = false
			st.put_gen++
			st.waiters.wake_first()
		}
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'put interrupted')
		}
		return false
	}
}

// sq_take blocks until a producer hands over. null = timeout.
fn sq_take(mut vm core.Vm, recv core.ObjectRef, mut ts &core.ThreadState, timed_ms i64) !core.JavaValue {
	mut st := vm.sq_state_for(recv)
	deadline := core.juc_deadline(timed_ms)
	for {
		st.mu.lock()
		if st.has_put {
			v := st.put_val
			st.has_put = false
			st.put_gen++
			st.cur_ch.try_push(true)
			st.waiters.wake_first()
			st.mu.unlock()
			return v
		}
		st.waiting_take = true
		ch, token := st.takers.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue // re-check has_put at the top
		}
		st.mu.lock()
		st.takers.remove(token)
		if !st.has_put {
			st.waiting_take = false
		}
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'take interrupted')
		}
		return core.null_value()
	}
}

fn register_synchronous_queue(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/SynchronousQueue'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Queue', 'java/util/concurrent/BlockingQueue']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.sq_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.sq_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('put', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = sq_put(mut vm, ctx.receiver, args[0], mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('offer', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(sq_put(mut vm, ctx.receiver, args[0], mut ctx.thread, 0)!)
			}),
			core.jdk_method('offer', '(Ljava/lang/Object;JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				return core.bool_value(sq_put(mut vm, ctx.receiver, args[0], mut ctx.thread, ms)!)
			}),
			core.jdk_method('take', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return sq_take(mut vm, ctx.receiver, mut ctx.thread, -1)!
			}),
			core.jdk_method('poll', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return sq_take(mut vm, ctx.receiver, mut ctx.thread, 0)!
			}),
			core.jdk_method('poll', '(JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				return sq_take(mut vm, ctx.receiver, mut ctx.thread, ms)!
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ok := sq_put(mut vm, ctx.receiver, args[0], mut ctx.thread, 0)!
				if !ok {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalStateException', 'Queue full')
				}
				return core.bool_value(true)
			}),
			core.jdk_method('remove', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				v := sq_take(mut vm, ctx.receiver, mut ctx.thread, 0)!
				if core.is_null(v) {
					return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'queue empty')
				}
				return v
			}),
			core.jdk_method('peek', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.null_value()
			}),
			core.jdk_method('element', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'queue empty')
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(0)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(true)
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(false)
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('remainingCapacity', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(0)
			}),
		]
	)
}

// --------------------------------------------------------------------------
// priority queues
// --------------------------------------------------------------------------

// pq_sift_up / pq_sift_down over o.jlist using values_le (a <= b).
fn pq_sift_up(mut vm core.Vm, mut items []core.JavaValue, start int, mut ts &core.ThreadState, cmp u64) ! {
	mut i := start
	for i > 0 {
		parent := (i - 1) / 2
		le := values_le(mut vm, items[i], items[parent], cmp, mut ts) or { return err }
		if !le {
			break
		}
		items[i], items[parent] = items[parent], items[i]
		i = parent
	}
	return
}

fn pq_sift_down(mut vm core.Vm, mut items []core.JavaValue, mut ts &core.ThreadState, cmp u64) ! {
	n := items.len
	mut i := 0
	for {
		l := 2 * i + 1
		if l >= n {
			break
		}
		mut small := l
		if l + 1 < n {
			le := values_le(mut vm, items[l + 1], items[l], cmp, mut ts) or { return err }
			if le {
				small = l + 1
			}
		}
		le := values_le(mut vm, items[small], items[i], cmp, mut ts) or { return err }
		if !le {
			break
		}
		items[i], items[small] = items[small], items[i]
		i = small
	}
	return
}

// pq_push / pq_pop shared by PriorityQueue and PriorityBlockingQueue.
fn pq_push(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState, cmp u64) ! {
	mut o := vm.heap(recv)!
	mut items := o.jlist or { []core.JavaValue{} }
	items << v
	pq_sift_up(mut vm, mut items, items.len - 1, mut ts, cmp) or { return err }
	o.jlist = items
}

fn pq_pop(mut vm core.Vm, recv core.ObjectRef, mut ts &core.ThreadState, cmp u64) !core.JavaValue {
	mut o := vm.heap(recv)!
	mut items := o.jlist or { []core.JavaValue{} }
	if items.len == 0 {
		return core.null_value()
	}
	v := items[0]
	last := items[items.len - 1]
	items.delete(items.len - 1)
	if items.len > 0 {
		items[0] = last
		pq_sift_down(mut vm, mut items, mut ts, cmp) or { return err }
	}
	o.jlist = items
	return v
}

fn pq_state_of(mut vm core.Vm, recv core.ObjectRef) !u64 {
	mut st := vm.pbq_state_for(recv, 0)
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	return st.cmp
}

fn register_priority_queues(mut vm core.Vm) {
	for cls in ['java/util/PriorityQueue', 'java/util/concurrent/PriorityBlockingQueue'] {
		mut ms := []core.JdkMethod{}
		ms << core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_ = vm.pbq_state_for(ctx.receiver, 0)
			return core.void_value()
		})
		ms << core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_ = vm.pbq_state_for(ctx.receiver, 0)
			return core.void_value()
		})
		ms << core.jdk_method('<init>', '(Ljava/util/Comparator;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut cmp := u64(0)
			if !core.is_null(args[0]) {
				cmp = args[0].ref.id
			}
			_ = vm.pbq_state_for(ctx.receiver, cmp)
			return core.void_value()
		})
		ms << core.jdk_method('<init>', '(Ljava/util/Collection;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			_ = vm.pbq_state_for(ctx.receiver, 0)
			if !core.is_null(args[0]) {
				co := vm.heap(args[0].ref)!
				citems := co.jlist or { []core.JavaValue{} }
				mut o := vm.heap(ctx.receiver)!
				o.jlist = citems.clone()
			}
			return core.void_value()
		})
		ms << core.jdk_method('offer', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'null element')
			}
			mut cmp := pq_state_of(mut vm, ctx.receiver) or { return err }
			pq_push(mut vm, ctx.receiver, args[0], mut ctx.thread, cmp) or { return err }
			return core.bool_value(true)
		})
		ms << core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'null element')
			}
			mut cmp := pq_state_of(mut vm, ctx.receiver) or { return err }
			pq_push(mut vm, ctx.receiver, args[0], mut ctx.thread, cmp) or { return err }
			return core.bool_value(true)
		})
		ms << core.jdk_method('poll', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut cmp := pq_state_of(mut vm, ctx.receiver) or { return err }
			return pq_pop(mut vm, ctx.receiver, mut ctx.thread, cmp) or { return err }
		})
		ms << core.jdk_method('remove', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut cmp := pq_state_of(mut vm, ctx.receiver) or { return err }
			v := pq_pop(mut vm, ctx.receiver, mut ctx.thread, cmp) or { return err }
			if core.is_null(v) {
				return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'queue empty')
			}
			return v
		})
		ms << core.jdk_method('peek', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			mut st := vm.pbq_state_for(ctx.receiver, 0)
			st.mu.lock()
			defer {
				st.mu.unlock()
			}
			mut items := o.jlist or { []core.JavaValue{} }
			if items.len == 0 {
				return core.null_value()
			}
			return items[0]
		})
		ms << core.jdk_method('element', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			mut st := vm.pbq_state_for(ctx.receiver, 0)
			st.mu.lock()
			defer {
				st.mu.unlock()
			}
			mut items := o.jlist or { []core.JavaValue{} }
			if items.len == 0 {
				return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'queue empty')
			}
			return items[0]
		})
		ms << core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			mut items := o.jlist or { []core.JavaValue{} }
			return core.int_value(items.len)
		})
		ms << core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			mut items := o.jlist or { []core.JavaValue{} }
			return core.bool_value(items.len == 0)
		})
		ms << core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.jlist = []core.JavaValue{}
			return core.void_value()
		})
		vm.register_jdk_class(
			name:    cls
			super_c: 'java/lang/Object'
			ifaces:  if cls == 'java/util/concurrent/PriorityBlockingQueue' { ['java/util/Queue', 'java/util/concurrent/BlockingQueue'] } else { ['java/util/Queue', 'java/util/Collection'] }
			methods: ms
		)
	}
	// PriorityBlockingQueue.take blocks when empty
	vm.register_native('java/util/concurrent/PriorityBlockingQueue', 'take', '()Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut st := vm.pbq_state_for(ctx.receiver, 0)
			deadline := i64(-1)
			for {
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				st.mu.lock()
				if items.len > 0 {
					v := items[0]
					last := items[items.len - 1]
					items.delete(items.len - 1)
					if items.len > 0 {
						items[0] = last
					}
					cmp := st.cmp
					st.mu.unlock()
					if items.len > 0 {
						pq_sift_down(mut vm, mut items, mut ctx.thread, cmp) or { return err }
					}
					o.jlist = items
					return v
				}
				ch, token := st.queue.enqueue()
				st.mu.unlock()
				pr := core.juc_park(ch, mut ctx.thread, deadline)
				if pr == .wake {
					continue
				}
				st.mu.lock()
				st.queue.remove(token)
				st.mu.unlock()
				if pr == .interrupt {
					return vm.throw_java(mut ctx.thread, 'java/lang/InterruptedException', 'take interrupted')
				}
				return core.null_value()
			}
		})
}

// --------------------------------------------------------------------------
// LinkedBlockingQueue / ArrayBlockingQueue / LinkedBlockingDeque
// --------------------------------------------------------------------------

fn register_linked_array_queues(mut vm core.Vm) {
	register_blocking_queue_class(mut vm, 'java/util/concurrent/LinkedBlockingQueue', ['java/util/Queue', 'java/util/concurrent/BlockingQueue'])
	vm.register_jdk_class(
		name:    'java/util/concurrent/LinkedBlockingQueue'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.lbq_state_for(ctx.receiver, -1)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'capacity <= 0')
				}
				_ = vm.lbq_state_for(ctx.receiver, args[0].i)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/util/Collection;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = vm.lbq_state_for(ctx.receiver, -1)
				if !core.is_null(args[0]) {
					co := vm.heap(args[0].ref)!
					citems := co.jlist or { []core.JavaValue{} }
					mut o := vm.heap(ctx.receiver)!
					o.jlist = citems.clone()
				}
				return core.void_value()
			}),
		]
	)
	register_blocking_queue_class(mut vm, 'java/util/concurrent/ArrayBlockingQueue', ['java/util/Queue', 'java/util/concurrent/BlockingQueue'])
	vm.register_jdk_class(
		name:    'java/util/concurrent/ArrayBlockingQueue'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'capacity <= 0')
				}
				_ = vm.lbq_state_for(ctx.receiver, args[0].i)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(IZ)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'capacity <= 0')
				}
				_ = vm.lbq_state_for(ctx.receiver, args[0].i)
				return core.void_value()
			}),
		]
	)
}

fn register_linked_blocking_deque(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/LinkedBlockingDeque'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Queue', 'java/util/Deque', 'java/util/concurrent/BlockingQueue', 'java/util/concurrent/BlockingDeque']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.lbq_state_for(ctx.receiver, -1)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i <= 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'capacity <= 0')
				}
				_ = vm.lbq_state_for(ctx.receiver, args[0].i)
				return core.void_value()
			}),
			core.jdk_method('addFirst', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ok := lbd_insert(mut vm, ctx.receiver, args[0], true, mut ctx.thread, -1) or { return err }
				if !ok {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalStateException', 'Deque full')
				}
				return core.void_value()
			}),
			core.jdk_method('addLast', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ok := lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, -1) or { return err }
				if !ok {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalStateException', 'Deque full')
				}
				return core.void_value()
			}),
			core.jdk_method('offerFirst', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(lbd_insert(mut vm, ctx.receiver, args[0], true, mut ctx.thread, 0) or { return err })
			}),
			core.jdk_method('offerLast', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, 0) or { return err })
			}),
			core.jdk_method('putFirst', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = lbd_insert(mut vm, ctx.receiver, args[0], true, mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('putLast', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('offerFirst', '(Ljava/lang/Object;JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				return core.bool_value(lbd_insert(mut vm, ctx.receiver, args[0], true, mut ctx.thread, ms) or { return err })
			}),
			core.jdk_method('offerLast', '(Ljava/lang/Object;JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
				return core.bool_value(lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, ms) or { return err })
			}),
			core.jdk_method('pollFirst', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return lbd_remove(mut vm, ctx.receiver, true, mut ctx.thread, 0) or { return err }
			}),
			core.jdk_method('pollLast', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return lbd_remove(mut vm, ctx.receiver, false, mut ctx.thread, 0) or { return err }
			}),
			core.jdk_method('takeFirst', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return lbd_remove(mut vm, ctx.receiver, true, mut ctx.thread, -1)!
			}),
			core.jdk_method('takeLast', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return lbd_remove(mut vm, ctx.receiver, false, mut ctx.thread, -1)!
			}),
			core.jdk_method('pollFirst', '(JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				return lbd_remove(mut vm, ctx.receiver, true, mut ctx.thread, ms)!
			}),
			core.jdk_method('pollLast', '(JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				return lbd_remove(mut vm, ctx.receiver, false, mut ctx.thread, ms)!
			}),
			core.jdk_method('peekFirst', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut st := vm.lbq_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				mut items := o.jlist or { []core.JavaValue{} }
				if items.len == 0 {
					return core.null_value()
				}
				return items[0]
			}),
			core.jdk_method('peekLast', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut st := vm.lbq_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				mut items := o.jlist or { []core.JavaValue{} }
				if items.len == 0 {
					return core.null_value()
				}
				return items[items.len - 1]
			}),
			core.jdk_method('add', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ok := lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, -1) or { return err }
				if !ok {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalStateException', 'Deque full')
				}
				return core.bool_value(true)
			}),
			core.jdk_method('offer', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, 0) or { return err })
			}),
			core.jdk_method('put', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = lbd_insert(mut vm, ctx.receiver, args[0], false, mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('poll', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return lbd_remove(mut vm, ctx.receiver, true, mut ctx.thread, 0) or { return err }
			}),
			core.jdk_method('take', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return lbd_remove(mut vm, ctx.receiver, true, mut ctx.thread, -1)!
			}),
			core.jdk_method('peek', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut st := vm.lbq_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				items := o.jlist or { []core.JavaValue{} }
				if items.len == 0 {
					return core.null_value()
				}
				return items[0]
			}),
			core.jdk_method('remove', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				v := lbd_remove(mut vm, ctx.receiver, true, mut ctx.thread, 0) or { return err }
				if core.is_null(v) {
					return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'deque empty')
				}
				return v
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(q_size(mut vm, ctx.receiver)!)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(q_size(mut vm, ctx.receiver)! == 0)
			}),
			core.jdk_method('iterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				ao.jlist = items.clone()
				return vm.invoke_instance_by_name('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', arr, [], mut ctx.thread)!
			}),
			core.jdk_method('descendingIterator', '()Ljava/util/Iterator;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut items := o.jlist or { []core.JavaValue{} }
				arr := vm.alloc_instance('java/util/ArrayList', 0)!
				mut ao := vm.heap(arr)!
				mut rev := []core.JavaValue{}
				for i := items.len - 1; i >= 0; i-- {
					rev << items[i]
				}
				ao.jlist = rev
				return vm.invoke_instance_by_name('java/util/ArrayList', 'iterator', '()Ljava/util/Iterator;', arr, [], mut ctx.thread)!
			}),
		]
	)
}

// lbd_insert inserts at first/last, parking while full when timed_ms < 0
// (blocking), giving up when timed_ms == 0 (returns false), or after the
// timeout. true = inserted.
fn lbd_insert(mut vm core.Vm, recv core.ObjectRef, v core.JavaValue, first bool, mut ts &core.ThreadState, timed_ms i64) !bool {
	if core.is_null(v) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'null element')
	}
	mut st := vm.lbq_state_for(recv, 0)
	deadline := if timed_ms > 0 { core.juc_deadline(timed_ms) } else { i64(-1) }
	nonblocking := timed_ms == 0
	for {
		mut o := vm.heap(recv)!
		mut items := o.jlist or { []core.JavaValue{} }
		st.mu.lock()
		if st.cap < 0 || items.len < int(st.cap) {
			if first {
				items.insert(0, v)
			} else {
				items << v
			}
			o.jlist = items
			st.takers.wake_first()
			st.mu.unlock()
			return true
		}
		if nonblocking {
			st.mu.unlock()
			return false
		}
		ch, token := st.putters.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.putters.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'insert interrupted')
		}
		return false
	}
}

// lbd_remove removes from first/last, parking while empty when timed_ms < 0.
// null on empty (non-blocking or timeout).
fn lbd_remove(mut vm core.Vm, recv core.ObjectRef, first bool, mut ts &core.ThreadState, timed_ms i64) !core.JavaValue {
	mut st := vm.lbq_state_for(recv, 0)
	deadline := if timed_ms > 0 { core.juc_deadline(timed_ms) } else { i64(-1) }
	nonblocking := timed_ms == 0
	for {
		mut o := vm.heap(recv)!
		mut items := o.jlist or { []core.JavaValue{} }
		st.mu.lock()
		if items.len > 0 {
			mut v := core.null_value()
			if first {
				v = items[0]
				items.delete(0)
			} else {
				v = items[items.len - 1]
				items.delete(items.len - 1)
			}
			o.jlist = items
			st.putters.wake_first()
			st.mu.unlock()
			return v
		}
		if nonblocking {
			st.mu.unlock()
			return core.null_value()
		}
		ch, token := st.takers.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue
		}
		st.mu.lock()
		st.takers.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'remove interrupted')
		}
		return core.null_value()
	}
}

pub fn register_juc_queues(mut vm core.Vm) ! {
	vm.register_jdk_class(core.jdk_iface('java/util/Queue', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/Deque', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/BlockingQueue', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/BlockingDeque', []string{}))
	register_lock_support(mut vm)
	register_linked_array_queues(mut vm)
	register_linked_blocking_deque(mut vm)
	register_synchronous_queue(mut vm)
	register_priority_queues(mut vm)
}
