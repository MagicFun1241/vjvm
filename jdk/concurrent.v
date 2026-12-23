module jdk

import vjvm.core
import time

// java.util.concurrent essentials: ConcurrentHashMap, ReentrantLock +
// Condition (dedicated wait queues), CountDownLatch, atomics, basic
// CompletableFuture (inline dependent stages, async via detached threads),
// TimeUnit (enum via the registry machinery).

pub fn register_concurrent(mut vm core.Vm) ! {
	register_chm(mut vm)
	register_reentrant_lock(mut vm)
	register_latch(mut vm)
	register_atomics(mut vm)
	register_completable_future(mut vm)
	register_timeunit(mut vm)
	register_juc_exceptions(mut vm)
}

// --------------------------------------------------------------------------
// helpers
// --------------------------------------------------------------------------

// snapshot_map_entries copies the map entries so lambdas can run without
// holding the map lock (the V RwMutex is not recursive on Windows).
fn snapshot_map_entries(m &core.JavaMap) []core.MapEntry {
	mut out := []core.MapEntry{}
	for _, bucket in m.buckets {
		for e in bucket {
			out << e
		}
	}
	return out
}

// call_fn dispatches a Function/BiFunction lambda (SAM name `apply`).
fn call_fn(mut vm core.Vm, lam core.ObjectRef, sam string, desc string, args []core.JavaValue, mut ts &core.ThreadState) !core.JavaValue {
	o := vm.heap(lam)!
	return vm.invoke_virtual_dispatch(lam, o.class_name, none, sam, desc, args, mut ts)!
}

// call_consumer dispatches a Consumer/BiConsumer lambda (SAM name `accept`).
fn call_consumer(mut vm core.Vm, lam core.ObjectRef, desc string, args []core.JavaValue, mut ts &core.ThreadState) ! {
	o := vm.heap(lam)!
	vm.invoke_virtual_dispatch(lam, o.class_name, none, 'accept', desc, args, mut ts)!
}

// call_supplier dispatches a Supplier lambda (SAM name `get`).
fn call_supplier(mut vm core.Vm, lam core.ObjectRef, mut ts &core.ThreadState) !core.JavaValue {
	o := vm.heap(lam)!
	return vm.invoke_virtual_dispatch(lam, o.class_name, none, 'get', '()Ljava/lang/Object;', [], mut ts)!
}

// call_runnable dispatches a Runnable lambda (SAM name `run`).
fn call_runnable(mut vm core.Vm, lam core.ObjectRef, mut ts &core.ThreadState) ! {
	o := vm.heap(lam)!
	vm.invoke_virtual_dispatch(lam, o.class_name, none, 'run', '()V', [], mut ts)!
}

// atomic_val_for builds a slot/return value with the kind the wrapper's
// descriptor demands — cat2 mismatch (long where int is declared) shifts the
// interpreter stack by one slot and crashes downstream calls.
fn atomic_val_for(desc string, i i64) core.JavaValue {
	return if desc == 'J' { core.long_value(i) } else { core.int_value(int(i)) }
}

// timeunit_nanos_factor reads a TimeUnit constant's name slot and returns
// the number of nanoseconds in one unit.
fn timeunit_nanos_factor(mut vm core.Vm, unit_ref core.ObjectRef) !i64 {
	rc := vm.resolve_class('java/util/concurrent/TimeUnit')!
	nv := vm.inst_slot(rc, unit_ref, 'name:Ljava/lang/String;')!
	name := vm.string_of(nv)!
	return match name {
		'NANOSECONDS' { i64(1) }
		'MICROSECONDS' { i64(1_000) }
		'MILLISECONDS' { i64(1_000_000) }
		'SECONDS' { i64(1_000_000_000) }
		'MINUTES' { i64(60_000_000_000) }
		'HOURS' { i64(3_600_000_000_000) }
		'DAYS' { i64(86_400_000_000_000) }
		else { i64(1_000_000) }
	}
}

// timeunit_to_ms converts (amount, unit) to milliseconds.
fn timeunit_to_ms(mut vm core.Vm, amount i64, unit_ref core.ObjectRef) !i64 {
	f := timeunit_nanos_factor(mut vm, unit_ref)!
	return amount * f / i64(1_000_000)
}

// --------------------------------------------------------------------------
// ConcurrentHashMap
// --------------------------------------------------------------------------

fn register_chm(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/ConcurrentHashMap'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/Map']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				// eager map + state creation so concurrent access never races
				// on the one-shot lazy paths
				_ = vm.jmap_of(ctx.receiver)!
				_ = vm.chm_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.jmap_of(ctx.receiver)!
				_ = vm.chm_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('put', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) || core.is_null(args[1]) {
					return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'CHM entry')
				}
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return vm.jmap_put(mut ctx.thread, mut m, args[0], args[1]) or { return err }
			}),
			core.jdk_method('putIfAbsent', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if cur.found {
					return core.reference_value(cur.entry.val)
				}
				return vm.jmap_put(mut ctx.thread, mut m, args[0], args[1]) or { return err }
			}),
			core.jdk_method('get', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				defer {
					st.mu.runlock()
				}
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if !cur.found {
					return core.null_value()
				}
				return core.reference_value(cur.entry.val)
			}),
			core.jdk_method('getOrDefault', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				defer {
					st.mu.runlock()
				}
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if !cur.found {
					return args[1]
				}
				return core.reference_value(cur.entry.val)
			}),
			core.jdk_method('containsKey', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				defer {
					st.mu.runlock()
				}
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				return core.bool_value(cur.found)
			}),
			core.jdk_method('contains', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				defer {
					st.mu.runlock()
				}
				for _, bucket in m.buckets {
					for e in bucket {
						if e.val.id == args[0].ref.id {
							return core.bool_value(true)
						}
					}
				}
				return core.bool_value(false)
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
			}),
			core.jdk_method('remove', '(Ljava/lang/Object;Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if !cur.found {
					return core.bool_value(false)
				}
				if cur.entry.val.id != args[1].ref.id {
					return core.bool_value(false)
				}
				_ = vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
				return core.bool_value(true)
			}),
			core.jdk_method('size', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				defer {
					st.mu.runlock()
				}
				return core.int_value(m.size)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				defer {
					st.mu.runlock()
				}
				return core.bool_value(m.size == 0)
			}),
			core.jdk_method('clear', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut o := vm.heap(ctx.receiver)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				return core.void_value()
			}),
			core.jdk_method('computeIfAbsent', '(Ljava/lang/Object;Ljava/util/function/Function;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or {
					st.mu.runlock()
					return err
				}
				st.mu.runlock()
				if cur.found {
					return core.reference_value(cur.entry.val)
				}
				// run the mapping function OUTSIDE the lock (lambdas may call
				// back into the map); re-check before installing
				v := call_fn(mut vm, args[1].ref, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [args[0]], mut ctx.thread)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				cur2 := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or { return err }
				if cur2.found {
					return core.reference_value(cur2.entry.val)
				}
				_ = vm.jmap_put(mut ctx.thread, mut m, args[0], v) or { return err }
				return v
			}),
			core.jdk_method('compute', '(Ljava/lang/Object;Ljava/util/function/BiFunction;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or {
					st.mu.runlock()
					return err
				}
				mut old := core.null_value()
				if cur.found {
					old = core.reference_value(cur.entry.val)
				}
				st.mu.runlock()
				v := call_fn(mut vm, args[1].ref, 'apply', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', [args[0], old], mut ctx.thread)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if core.is_null(v) {
					_ = vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
					return core.null_value()
				}
				_ = vm.jmap_put(mut ctx.thread, mut m, args[0], v) or { return err }
				return v
			}),
			core.jdk_method('merge', '(Ljava/lang/Object;Ljava/lang/Object;Ljava/util/function/BiFunction;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				mut m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				cur := vm.jmap_get_entry(mut ctx.thread, m, args[0]) or {
					st.mu.runlock()
					return err
				}
				mut old := core.null_value()
				if cur.found {
					old = core.reference_value(cur.entry.val)
				}
				st.mu.runlock()
				if core.is_null(old) {
					st.mu.lock()
					defer {
						st.mu.unlock()
					}
					_ = vm.jmap_put(mut ctx.thread, mut m, args[0], args[1]) or { return err }
					return args[1]
				}
				v := call_fn(mut vm, args[2].ref, 'apply', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', [old, args[1]], mut ctx.thread)!
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if core.is_null(v) {
					_ = vm.jmap_remove(mut ctx.thread, mut m, args[0]) or { return err }
					return core.null_value()
				}
				_ = vm.jmap_put(mut ctx.thread, mut m, args[0], v) or { return err }
				return v
			}),
			core.jdk_method('forEach', '(Ljava/util/function/BiConsumer;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				snap := snapshot_map_entries(m)
				st.mu.runlock()
				for e in snap {
					call_consumer(mut vm, args[0].ref, '(Ljava/lang/Object;Ljava/lang/Object;)V', [
						core.reference_value(e.key),
						core.reference_value(e.val),
					], mut ctx.thread)!
				}
				return core.void_value()
			}),
			core.jdk_method('keySet', '()Ljava/util/Set;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				snap := snapshot_map_entries(m)
				st.mu.runlock()
				set_ref := vm.alloc_instance('java/util/HashSet', 0)!
				mut so := vm.heap(set_ref)!
				mut inner := &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
				for e in snap {
					_ = vm.jmap_put(mut ctx.thread, mut inner, core.reference_value(e.key), core.reference_value(e.key)) or { continue }
				}
				so.jmap = inner
				return core.reference_value(set_ref)
			}),
			core.jdk_method('values', '()Ljava/util/Collection;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				snap := snapshot_map_entries(m)
				st.mu.runlock()
				list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
				mut lo := vm.heap(list_ref)!
				mut vals := []core.JavaValue{}
				for e in snap {
					vals << core.reference_value(e.val)
				}
				lo.jlist = vals
				return core.reference_value(list_ref)
			}),
			core.jdk_method('entrySet', '()Ljava/util/Set;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				snap := snapshot_map_entries(m)
				st.mu.runlock()
				list_ref := vm.alloc_instance('java/util/ArrayList', 0)!
				mut lo := vm.heap(list_ref)!
				mut entries := []core.JavaValue{}
				for e in snap {
					nref := vm.alloc_instance('java/util/HashMap$Node', 2)!
					mut no := vm.heap(nref)!
					no.slots[0] = core.reference_value(e.key)
					no.slots[1] = core.reference_value(e.val)
					entries << core.reference_value(nref)
				}
				lo.jlist = entries
				return core.reference_value(list_ref)
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.chm_state_for(ctx.receiver)
				m := vm.jmap_of(ctx.receiver)!
				st.mu.rlock()
				snap := snapshot_map_entries(m)
				st.mu.runlock()
				mut out := []u16{}
				out << u16(`{`)
				mut first := true
				for e in snap {
					if !first {
						out << core.string_to_units(', ')
					}
					first = false
					ko := vm.heap(e.key)!
					if ko.kind == .string {
						out << ko.units
					} else {
						out << core.string_to_units(vm.java_tostring_value(e.key, mut ctx.thread)!)
					}
					out << u16(`=`)
					vo := vm.heap(e.val) or { continue }
					if vo.kind == .string {
						out << vo.units
					} else {
						out << core.string_to_units(vm.java_tostring_value(e.val, mut ctx.thread)!)
					}
				}
				out << u16(`}`)
				return vm.new_java_string(out)!
			}),
		]
	)
}

// --------------------------------------------------------------------------
// ReentrantLock + Condition
// --------------------------------------------------------------------------

// rlock_try_claim attempts one acquisition. barge=true (tryLock) ignores
// queue position; on a fair lock a plain lock() call must queue behind
// existing waiters.
fn rlock_try_claim(mut st &core.RLockState, mut ts &core.ThreadState, barge bool) bool {
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.owner == ts.id {
		st.count++
		return true
	}
	if st.owner == 0 && (!st.fair || barge || !st.queue.has_live()) {
		st.owner = ts.id
		st.count++
		return true
	}
	return false
}

// rlock_acquire blocks until ts owns the lock. timed_ms < 0 waits forever.
// interruptible throws InterruptedException. Returns false only on timeout.
fn rlock_acquire(mut vm core.Vm, mut st &core.RLockState, mut ts &core.ThreadState, timed_ms i64, interruptible bool) !bool {
	deadline := core.juc_deadline(timed_ms)
	for {
		if rlock_try_claim(mut st, mut ts, false) {
			return true
		}
		st.mu.lock()
		ch, token := st.queue.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue // re-claim at the top of the outer loop
		}
		st.mu.lock()
		st.queue.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			if interruptible {
				return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'lock interrupted')
			}
			if deadline >= 0 && time.now().unix_milli() >= deadline {
				return false
			}
			continue
		}
		// timeout
		return false
	}
}

// rlock_release drops one hold count level; at zero releases ownership and
// wakes the next waiter.
fn rlock_release(mut vm core.Vm, mut st &core.RLockState, mut ts &core.ThreadState) ! {
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.owner != ts.id {
		return vm.throw_java(mut ts, 'java/lang/IllegalMonitorStateException', 'unlock without lock')
	}
	st.count--
	if st.count == 0 {
		st.owner = 0
		st.queue.wake_first()
	}
}

fn register_reentrant_lock(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/locks/Lock', []string{}))
	vm.register_jdk_class(
		name:    'java/util/concurrent/locks/ReentrantLock'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/locks/Lock']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.rlock_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				st.fair = args[0].i != 0
				return core.void_value()
			}),
			core.jdk_method('lock', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				_ = rlock_acquire(mut vm, mut st, mut ctx.thread, -1, false)!
				return core.void_value()
			}),
			core.jdk_method('lockInterruptibly', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				_ = rlock_acquire(mut vm, mut st, mut ctx.thread, -1, true)!
				return core.void_value()
			}),
			core.jdk_method('tryLock', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				got := rlock_try_claim(mut st, mut ctx.thread, true)
				return core.bool_value(got)
			}),
			core.jdk_method('tryLock', '(JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				got := rlock_acquire(mut vm, mut st, mut ctx.thread, ms, true)!
				return core.bool_value(got)
			}),
			core.jdk_method('unlock', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				rlock_release(mut vm, mut st, mut ctx.thread)!
				return core.void_value()
			}),
			core.jdk_method('isHeldByCurrentThread', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.owner == ctx.thread.id)
			}),
			core.jdk_method('isLocked', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.owner != 0)
			}),
			core.jdk_method('getHoldCount', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.owner != ctx.thread.id {
					return core.int_value(0)
				}
				return core.int_value(int(st.count))
			}),
			core.jdk_method('isFair', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.rlock_state_for(ctx.receiver)
				return core.bool_value(st.fair)
			}),
			core.jdk_method('newCondition', '()Ljava/util/concurrent/locks/Condition;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/locks/Condition', 0)!
				_ = vm.cond_state_for(ref, ctx.receiver)
				return core.reference_value(ref)
			}),
		]
	)
	register_condition(mut vm)
}

fn register_condition(mut vm core.Vm) {
	vm.register_jdk_class(
		name:     'java/util/concurrent/locks/Condition'
		super_c:  'java/lang/Object'
		is_iface: true
		methods: [
			core.jdk_method('await', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = cond_await(mut vm, ctx.receiver, mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('await', '(JLjava/util/concurrent/TimeUnit;)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				_ = cond_await(mut vm, ctx.receiver, mut ctx.thread, ms)!
				return args[0]
			}),
			core.jdk_method('awaitNanos', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := args[0].i / i64(1_000_000)
				_ = cond_await(mut vm, ctx.receiver, mut ctx.thread, ms)!
				return args[0]
			}),
			core.jdk_method('signal', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				cond_signal(mut vm, ctx.receiver, mut ctx.thread, false)!
				return core.void_value()
			}),
			core.jdk_method('signalAll', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				cond_signal(mut vm, ctx.receiver, mut ctx.thread, true)!
				return core.void_value()
			}),
		]
	)
}

// cond_await releases the owning lock fully, parks on the condition's
// dedicated queue, then re-acquires. Throws InterruptedException when
// interrupted; returns false on timeout.
fn cond_await(mut vm core.Vm, cond_ref core.ObjectRef, mut ts &core.ThreadState, timed_ms i64) !bool {
	cs := vm.cond_state_for(cond_ref, core.null_ref)
	mut st := vm.rlock_state_for(cs.lock_ref)
	st.mu.lock()
	if st.owner != ts.id {
		st.mu.unlock()
		return vm.throw_java(mut ts, 'java/lang/IllegalMonitorStateException', 'await without lock')
	}
	st.count = 0
	st.owner = 0
	st.queue.wake_first()
	ch, token := cs.queue.enqueue()
	st.mu.unlock()

	deadline := core.juc_deadline(timed_ms)
	pr := core.juc_park(ch, mut ts, deadline)
	if pr != .wake {
		cs.mu.lock()
		cs.queue.remove(token)
		cs.mu.unlock()
	}
	// re-acquire with the saved depth (spec: re-acquire even when interrupted)
	for {
		st.mu.lock()
		if st.owner == 0 || st.owner == ts.id {
			st.owner = ts.id
			st.count = 1
			st.mu.unlock()
			break
		}
		st.mu.unlock()
		time.sleep(1 * time.millisecond)
	}
	if pr == .interrupt {
		return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'await interrupted')
	}
	if pr == .timeout {
		return false
	}
	return true
}

fn cond_signal(mut vm core.Vm, cond_ref core.ObjectRef, mut ts &core.ThreadState, all bool) ! {
	cs := vm.cond_state_for(cond_ref, core.null_ref)
	mut st := vm.rlock_state_for(cs.lock_ref)
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	if st.owner != ts.id {
		return vm.throw_java(mut ts, 'java/lang/IllegalMonitorStateException', 'signal without lock')
	}
	cs.mu.lock()
	defer {
		cs.mu.unlock()
	}
	if all {
		cs.queue.wake_all()
	} else {
		cs.queue.wake_first()
	}
}

// --------------------------------------------------------------------------
// CountDownLatch
// --------------------------------------------------------------------------

fn register_latch(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/util/concurrent/CountDownLatch'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[0].i < 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'count < 0')
				}
				_ = vm.cdl_state_for(ctx.receiver, args[0].i)
				return core.void_value()
			}),
			core.jdk_method('countDown', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cdl_state_for(ctx.receiver, 0)
				st.mu.lock()
				if st.count > 0 {
					st.count--
				}
				if st.count == 0 {
					st.queue.wake_all()
				}
				st.mu.unlock()
				return core.void_value()
			}),
			core.jdk_method('await', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = latch_await(mut vm, ctx.receiver, mut ctx.thread, -1)!
				return core.void_value()
			}),
			core.jdk_method('await', '(JLjava/util/concurrent/TimeUnit;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				ok := latch_await(mut vm, ctx.receiver, mut ctx.thread, ms)!
				return core.bool_value(ok)
			}),
			core.jdk_method('getCount', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cdl_state_for(ctx.receiver, 0)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.long_value(st.count)
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cdl_state_for(ctx.receiver, 0)
				st.mu.lock()
				c := st.count
				st.mu.unlock()
				return vm.new_java_string(core.string_to_units('CountDownLatch[count = ${c}]'))!
			}),
		]
	)
}

// latch_await blocks until the count reaches zero; false on timeout.
fn latch_await(mut vm core.Vm, latch_ref core.ObjectRef, mut ts &core.ThreadState, timed_ms i64) !bool {
	mut st := vm.cdl_state_for(latch_ref, 0)
	deadline := core.juc_deadline(timed_ms)
	for {
		st.mu.lock()
		if st.count == 0 {
			st.mu.unlock()
			return true
		}
		ch, token := st.queue.enqueue()
		st.mu.unlock()
		pr := core.juc_park(ch, mut ts, deadline)
		if pr == .wake {
			continue // re-check the count at the top
		}
		st.mu.lock()
		st.queue.remove(token)
		st.mu.unlock()
		if pr == .interrupt {
			return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'latch interrupted')
		}
		return false
	}
}

// --------------------------------------------------------------------------
// atomics
// --------------------------------------------------------------------------

const atomic_int_specs = [
	['java/util/concurrent/atomic/AtomicInteger', 'I'],
	['java/util/concurrent/atomic/AtomicLong', 'J'],
]

fn register_atomics(mut vm core.Vm) {
	for sp in atomic_int_specs {
		cls := sp[0]
		vdesc := sp[1]
		key := 'value:${vdesc}'
		vm.register_jdk_class(
			name:    cls
			super_c: 'java/lang/Object'
			fields:  [core.jdk_field('value', vdesc)]
			methods: [
				core.jdk_method('<init>', '(${vdesc})V', fn [cls, key] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.set_inst_slot(rc, ctx.receiver, key, args[0])!
					return core.void_value()
				}),
				core.jdk_method('<init>', '()V', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, 0))!
					return core.void_value()
				}),
				core.jdk_method('get', '()${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					return vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
				}),
				core.jdk_method('set', '(${vdesc})V', fn [cls, key] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					vm.set_inst_slot(rc, ctx.receiver, key, args[0])!
					return core.void_value()
				}),
				core.jdk_method('lazySet', '(${vdesc})V', fn [cls, key] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					vm.set_inst_slot(rc, ctx.receiver, key, args[0])!
					return core.void_value()
				}),
				core.jdk_method('getAndSet', '(${vdesc})${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, args[0])!
					return old
				}),
				core.jdk_method('getAndIncrement', '()${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, old.i + 1))!
					return old
				}),
				core.jdk_method('getAndDecrement', '()${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, old.i - 1))!
					return old
				}),
				core.jdk_method('incrementAndGet', '()${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, old.i + 1))!
					return atomic_val_for(vdesc, old.i + 1)
				}),
				core.jdk_method('decrementAndGet', '()${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, old.i - 1))!
					return atomic_val_for(vdesc, old.i - 1)
				}),
				core.jdk_method('addAndGet', '(${vdesc})${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, old.i + args[0].i))!
					return atomic_val_for(vdesc, old.i + args[0].i)
				}),
				core.jdk_method('getAndAdd', '(${vdesc})${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					vm.set_inst_slot(rc, ctx.receiver, key, atomic_val_for(vdesc, old.i + args[0].i))!
					return old
				}),
				core.jdk_method('compareAndSet', '(${vdesc}${vdesc})Z', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					cur := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					if cur.i == args[0].i {
						vm.set_inst_slot(rc, ctx.receiver, key, args[1])!
						return core.bool_value(true)
					}
					return core.bool_value(false)
				}),
				core.jdk_method('weakCompareAndSet', '(${vdesc}${vdesc})Z', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					cur := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					if cur.i == args[0].i {
						vm.set_inst_slot(rc, ctx.receiver, key, args[1])!
						return core.bool_value(true)
					}
					return core.bool_value(false)
				}),
				core.jdk_method('updateAndGet', '(Ljava/util/function/IntUnaryOperator;)${vdesc}', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					old := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					v := vm.invoke_virtual_dispatch(args[0].ref, 'java/util/function/IntUnaryOperator', none, 'applyAsInt', '(I)I', [old], mut ctx.thread)!
					vm.set_inst_slot(rc, ctx.receiver, key, core.long_value(v.i))!
					return atomic_val_for(vdesc, v.i)
				}),
				core.jdk_method('toString', '()Ljava/lang/String;', fn [cls, key, vdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					rc := vm.resolve_class(cls)!
					v := vm.inst_slot(rc, ctx.receiver, key) or { atomic_val_for(vdesc, 0) }
					return vm.new_java_string(core.string_to_units('${v.i}'))!
				}),
			]
		)
	}

	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/AtomicBoolean'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('value', 'Z')]
		methods: [
			core.jdk_method('<init>', '(Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicBoolean')!
				vm.set_inst_slot(rc, ctx.receiver, 'value:Z', args[0])!
				return core.void_value()
			}),
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicBoolean')!
				vm.set_inst_slot(rc, ctx.receiver, 'value:Z', core.bool_value(false))!
				return core.void_value()
			}),
			core.jdk_method('get', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicBoolean')!
				return vm.inst_slot(rc, ctx.receiver, 'value:Z') or { core.bool_value(false) }
			}),
			core.jdk_method('set', '(Z)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicBoolean')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				vm.set_inst_slot(rc, ctx.receiver, 'value:Z', args[0])!
				return core.void_value()
			}),
			core.jdk_method('getAndSet', '(Z)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicBoolean')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				old := vm.inst_slot(rc, ctx.receiver, 'value:Z') or { core.bool_value(false) }
				vm.set_inst_slot(rc, ctx.receiver, 'value:Z', args[0])!
				return old
			}),
			core.jdk_method('compareAndSet', '(ZZ)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicBoolean')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				cur := vm.inst_slot(rc, ctx.receiver, 'value:Z') or { core.bool_value(false) }
				if cur.i == args[0].i {
					vm.set_inst_slot(rc, ctx.receiver, 'value:Z', args[1])!
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
		]
	)

	vm.register_jdk_class(
		name:    'java/util/concurrent/atomic/AtomicReference'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('value', 'Ljava/lang/Object;')]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicReference')!
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				return core.void_value()
			}),
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicReference')!
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', core.null_value())!
				return core.void_value()
			}),
			core.jdk_method('get', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicReference')!
				return vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
			}),
			core.jdk_method('set', '(Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				return core.void_value()
			}),
			core.jdk_method('getAndSet', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				old := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
				vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[0])!
				return old
			}),
			core.jdk_method('compareAndSet', '(Ljava/lang/Object;Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/util/concurrent/atomic/AtomicReference')!
				vm.inner.juc_sync.lock()
				defer {
					vm.inner.juc_sync.unlock()
				}
				cur := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
				if cur.ref.id == args[0].ref.id {
					vm.set_inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;', args[1])!
					return core.bool_value(true)
				}
				return core.bool_value(false)
			}),
		]
	)
}

// --------------------------------------------------------------------------
// CompletableFuture
// --------------------------------------------------------------------------

// cf_complete_with finishes a CF (normal or exceptional), wakes waiters, and
// runs dependent stages inline on the completing thread.
fn cf_complete_with(mut vm core.Vm, cf_ref core.ObjectRef, result core.JavaValue, ok bool, emsg string, mut ts &core.ThreadState) bool {
	mut st := vm.cf_state_for(cf_ref)
	st.mu.lock()
	if st.kind != .pending {
		st.mu.unlock()
		return false
	}
	if ok {
		st.kind = .done
		st.result = result
	} else {
		st.kind = .exc
		st.exc_msg = emsg
	}
	deps := st.deps
	st.deps = []
	st.queue.wake_all()
	st.mu.unlock()
	if ok {
		run_cf_deps(mut vm, deps, result, true, '', mut ts)
	} else {
		run_cf_deps(mut vm, deps, core.null_value(), false, emsg, mut ts)
	}
	return true
}

// run_cf_deps executes registered dependent stages. Kind semantics:
// 0 thenApply, 1 thenAccept, 2 thenCompose, 3 thenRun, 4 pipe (target
// adopts this outcome verbatim), 5 whenComplete.
// cf_exc_object resolves the Throwable for a failed CF: the stored exc_ref
// when completeExceptionally carried one, else a synthesized
// CompletionException carrying the message.
fn cf_exc_object(mut vm core.Vm, cf_ref core.ObjectRef, emsg string, mut ts &core.ThreadState) !core.ObjectRef {
	mut st := vm.cf_state_for(cf_ref)
	st.mu.lock()
	r := st.exc_ref
	st.mu.unlock()
	if r.id != 0 {
		return r
	}
	ref := vm.alloc_instance('java/util/concurrent/CompletionException', 1)!
	mut o := vm.heap(ref)!
	o.slots[0] = vm.new_java_string(core.string_to_units(emsg))!
	return ref
}

fn run_cf_deps(mut vm core.Vm, deps []core.CFDep, result core.JavaValue, ok bool, emsg string, mut ts &core.ThreadState) {
	for d in deps {
		if d.kind == 4 {
			if ok {
				cf_complete_with(mut vm, d.target_ref, result, true, '', mut ts)
			} else {
				cf_complete_with(mut vm, d.target_ref, core.null_value(), false, emsg, mut ts)
			}
			continue
		}
		if !ok && !(d.kind in [5, 6, 7, 8]) {
			// exceptional source propagates to functional dependents
			cf_complete_with(mut vm, d.target_ref, core.null_value(), false, emsg, mut ts)
			continue
		}
		match d.kind {
			0 {
				out := call_fn(mut vm, d.lam, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [result], mut ts) or {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				cf_complete_with(mut vm, d.target_ref, out, true, '', mut ts)
			}
			1 {
				call_consumer(mut vm, d.lam, '(Ljava/lang/Object;)V', [result], mut ts) or {
						cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				cf_complete_with(mut vm, d.target_ref, core.null_value(), true, '', mut ts)
			}
			2 {
				inner := call_fn(mut vm, d.lam, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [result], mut ts) or {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				if core.is_null(inner) {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, 'compose returned null', mut ts)
					continue
				}
				mut ist := vm.cf_state_for(inner.ref)
				ist.mu.lock()
				ikind := ist.kind
				iresult := ist.result
				iemsg := ist.exc_msg
				ist.mu.unlock()
				if ikind == .pending {
					// still running: adopt its outcome when it completes
					ist.mu.lock()
					ist.deps << core.CFDep{ target_ref: d.target_ref, lam: core.null_ref, kind: 4, src_ref: inner.ref }
					ist.mu.unlock()
				} else if ikind == .done {
					cf_complete_with(mut vm, d.target_ref, iresult, true, '', mut ts)
				} else {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, iemsg, mut ts)
				}
			}
			3 {
				call_runnable(mut vm, d.lam, mut ts) or {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				cf_complete_with(mut vm, d.target_ref, core.null_value(), true, '', mut ts)
			}
			5 {
				mut tex := core.null_value()
				if !ok {
					tex = core.reference_value(cf_exc_object(mut vm, d.src_ref, emsg, mut ts) or { core.null_ref })
				}
				passed := if ok { result } else { core.null_value() }
				call_consumer(mut vm, d.lam, '(Ljava/lang/Object;Ljava/lang/Object;)V', [passed, tex], mut ts) or {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				if ok {
					cf_complete_with(mut vm, d.target_ref, result, true, '', mut ts)
				} else {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, emsg, mut ts)
				}
			}
			6 {
				// handle: BiFunction(result, throwable) runs on both outcomes
				mut tex := core.null_value()
				if !ok {
					tex = core.reference_value(cf_exc_object(mut vm, d.src_ref, emsg, mut ts) or { core.null_ref })
				}
				passed := if ok { result } else { core.null_value() }
				out := call_fn(mut vm, d.lam, 'apply', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', [passed, tex], mut ts) or {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				cf_complete_with(mut vm, d.target_ref, out, true, '', mut ts)
			}
			7 {
				// exceptionally: normal completion pipes verbatim; failure runs
				// the recovery Function and its return becomes the result
				if ok {
					cf_complete_with(mut vm, d.target_ref, result, true, '', mut ts)
					continue
				}
				tex := core.reference_value(cf_exc_object(mut vm, d.src_ref, emsg, mut ts) or { core.null_ref })
				out := call_fn(mut vm, d.lam, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [tex], mut ts) or {
					cf_complete_with(mut vm, d.target_ref, core.null_value(), false, '${err}', mut ts)
					continue
				}
				cf_complete_with(mut vm, d.target_ref, out, true, '', mut ts)
			}
			8 {
				combo_record(mut vm, d.combo, d.slot, result, ok, emsg, mut ts)
			}
			else {}
		}
	}
}

// combo_record absorbs one source completion into a ComboState and fires the
// target when the trigger condition is met. Combo lambdas run OUTSIDE the
// combo mutex (they may call back into CF machinery).
fn combo_record(mut vm core.Vm, combo_id u64, slot int, result core.JavaValue, ok bool, emsg string, mut ts &core.ThreadState) {
	vm.inner.juc_sync.lock()
	mut c := ?&core.ComboState(none)
	if found := vm.inner.combo_states[combo_id] {
		c = found
	}
	vm.inner.juc_sync.unlock()
	mut cc := c or { return }
	mut fire := false
	mut fire_exc := false
	mut fire_val := core.null_value()
	mut fire_emsg := ''
	cc.mu.lock()
	if cc.fired || slot < 0 || slot >= cc.parts.len {
		cc.mu.unlock()
		return
	}
	mut p := &cc.parts[slot]
	if p.done {
		cc.mu.unlock()
		return
	}
	p.done = true
	p.ok = ok
	p.val = result
	p.emsg = emsg
	match cc.kind {
		0, 1, 2 {
			// both-family: any failure fails the target immediately
			if !ok {
				cc.fired = true
				fire_exc = true
				fire_emsg = emsg
			} else if cc.remaining == 1 {
				cc.fired = true
				fire = true
			}
		}
		3, 4, 5 {
			// either-family: first terminal outcome decides
			cc.fired = true
			if ok {
				fire = true
				fire_val = result
			} else {
				fire_exc = true
				fire_emsg = emsg
			}
		}
		6 {
			// allOf: any failure fails immediately; countdown to null-completion
			if !ok {
				cc.fired = true
				fire_exc = true
				fire_emsg = emsg
			} else if cc.remaining == 1 {
				cc.fired = true
				fire = true
			}
		}
		7 {
			// anyOf: first success wins; all-failed completes exceptionally
			if ok {
				cc.fired = true
				fire = true
				fire_val = result
			} else if cc.remaining == 1 {
				mut any_ok := false
				for part in cc.parts {
					if part.done && part.ok {
						any_ok = true
					}
				}
				if any_ok {
					cc.fired = true
					for part in cc.parts {
						if part.done && part.ok {
							fire = true
							fire_val = part.val
						}
					}
				} else {
					cc.fired = true
					fire_exc = true
					fire_emsg = emsg
				}
			}
		}
		else {}
	}
	cc.remaining--
	cc.mu.unlock()
	if fire_exc {
		cf_complete_with(mut vm, cc.target, core.null_value(), false, fire_emsg, mut ts)
		return
	}
	if !fire {
		return
	}
	match cc.kind {
		0 {
			out := call_fn(mut vm, cc.lam, 'apply', '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;', [cc.parts[0].val, cc.parts[1].val], mut ts) or {
				cf_complete_with(mut vm, cc.target, core.null_value(), false, '${err}', mut ts)
				return
			}
			cf_complete_with(mut vm, cc.target, out, true, '', mut ts)
		}
		1 {
			call_consumer(mut vm, cc.lam, '(Ljava/lang/Object;Ljava/lang/Object;)V', [cc.parts[0].val, cc.parts[1].val], mut ts) or {
				cf_complete_with(mut vm, cc.target, core.null_value(), false, '${err}', mut ts)
				return
			}
			cf_complete_with(mut vm, cc.target, core.null_value(), true, '', mut ts)
		}
		2 {
			call_runnable(mut vm, cc.lam, mut ts) or {
				cf_complete_with(mut vm, cc.target, core.null_value(), false, '${err}', mut ts)
				return
			}
			cf_complete_with(mut vm, cc.target, core.null_value(), true, '', mut ts)
		}
		3 {
			out := call_fn(mut vm, cc.lam, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [fire_val], mut ts) or {
				cf_complete_with(mut vm, cc.target, core.null_value(), false, '${err}', mut ts)
				return
			}
			cf_complete_with(mut vm, cc.target, out, true, '', mut ts)
		}
		4 {
			call_consumer(mut vm, cc.lam, '(Ljava/lang/Object;)V', [fire_val], mut ts) or {
				cf_complete_with(mut vm, cc.target, core.null_value(), false, '${err}', mut ts)
				return
			}
			cf_complete_with(mut vm, cc.target, core.null_value(), true, '', mut ts)
		}
		5 {
			call_runnable(mut vm, cc.lam, mut ts) or {
				cf_complete_with(mut vm, cc.target, core.null_value(), false, '${err}', mut ts)
				return
			}
			cf_complete_with(mut vm, cc.target, core.null_value(), true, '', mut ts)
		}
		6 {
			cf_complete_with(mut vm, cc.target, core.null_value(), true, '', mut ts)
		}
		7 {
			cf_complete_with(mut vm, cc.target, fire_val, true, '', mut ts)
		}
		else {}
	}
}

// cf_combo_dep registers a combo dep on one source CF.
fn cf_combo_dep(mut vm core.Vm, src core.ObjectRef, combo_id u64, slot int, mut ts &core.ThreadState) {
	mut st := vm.cf_state_for(src)
	st.mu.lock()
	if st.kind == .pending {
		st.deps << core.CFDep{ lam: core.null_ref, kind: 8, combo: combo_id, slot: slot, src_ref: src }
		st.mu.unlock()
		return
	}
	k := st.kind
	result := st.result
	emsg := st.exc_msg
	st.mu.unlock()
	dep := core.CFDep{ lam: core.null_ref, kind: 8, combo: combo_id, slot: slot, src_ref: src }
	if k == .done {
		run_cf_deps(mut vm, [dep], result, true, '', mut ts)
	} else {
		run_cf_deps(mut vm, [dep], core.null_value(), false, emsg, mut ts)
	}
}

// cf_wait blocks until the future completes. Returns its terminal snapshot.
// get() is interruptible (throws InterruptedException); join() is not.
fn cf_wait(mut vm core.Vm, cf_ref core.ObjectRef, mut ts &core.ThreadState, timed_ms i64, interruptible bool) !(core.CFStateKind, core.JavaValue, string) {
	mut st := vm.cf_state_for(cf_ref)
	deadline := core.juc_deadline(timed_ms)
	for {
		st.mu.lock()
		if st.kind != .pending {
			k := st.kind
			r := st.result
			e := st.exc_msg
			st.mu.unlock()
			return k, r, e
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
				return vm.throw_java(mut ts, 'java/lang/InterruptedException', 'future interrupted')
			}
			continue
		}
		return vm.throw_java(mut ts, 'java/util/concurrent/TimeoutException', 'future timeout')
	}
}

// cf_finish_get converts a terminal snapshot into the value get()/join()
// should return, throwing the Java-side wrapper exceptions.
fn cf_finish_get(mut vm core.Vm, mut ts &core.ThreadState, kind core.CFStateKind, result core.JavaValue, emsg string, cancelled bool, join bool) !core.JavaValue {
	if cancelled {
		return vm.throw_java(mut ts, 'java/util/concurrent/CancellationException', 'future cancelled')
	}
	if kind == .done {
		return result
	}
	if kind == .exc {
		if join {
			return vm.throw_java(mut ts, 'java/util/concurrent/CompletionException', emsg)
		}
		return vm.throw_java(mut ts, 'java/util/concurrent/ExecutionException', emsg)
	}
	return vm.throw_java(mut ts, 'java/util/concurrent/CancellationException', 'future cancelled')
}

// cf_async spawns a detached worker thread (fresh ThreadState) that runs a
// supplier/runnable and completes the CF with the outcome.
fn cf_async(mut vm core.Vm, cf_ref core.ObjectRef, lam core.ObjectRef, is_supplier bool) {
	tref := vm.alloc_instance('java/lang/Thread', 0) or { return }
	worker := vm.new_thread_state(tref) or { return }
	the_vm := vm
	cf := cf_ref
	l := lam
	tid := worker.id
	sup := is_supplier
	spawn fn [the_vm, cf, l, tid, sup] () {
		mut vm := the_vm
		mut ts := vm.juc_thread_by_id(tid) or { return }
		if sup {
			r := call_supplier(mut vm, l, mut ts) or {
				cf_complete_with(mut vm, cf, core.null_value(), false, '${err}', mut ts)
				vm.juc_finish_thread(tid)
				return
			}
			cf_complete_with(mut vm, cf, r, true, '', mut ts)
		} else {
			call_runnable(mut vm, l, mut ts) or {
				cf_complete_with(mut vm, cf, core.null_value(), false, '${err}', mut ts)
				vm.juc_finish_thread(tid)
				return
			}
			cf_complete_with(mut vm, cf, core.null_value(), true, '', mut ts)
		}
		vm.juc_finish_thread(tid)
	}()
}

fn register_completable_future(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/Future', []string{}))
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/CompletionStage', []string{}))
	vm.register_jdk_class(
		name:    'java/util/concurrent/Executor'
		super_c: 'java/lang/Object'
		is_iface: true
		methods: [
			core.jdk_method('execute', '(Ljava/lang/Runnable;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				// default: detached execution (executors override this native)
				call_runnable(mut vm, args[0].ref, mut ctx.thread)!
				return core.void_value()
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/concurrent/CompletableFuture'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/Future', 'java/util/concurrent/CompletionStage']
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				_ = vm.cf_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('complete', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(cf_complete_with(mut vm, ctx.receiver, args[0], true, '', mut ctx.thread))
			}),
			core.jdk_method('completeExceptionally', '(Ljava/lang/Throwable;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut emsg := 'exception'
				if !core.is_null(args[0]) {
					emsg = vm.java_tostring_value(args[0].ref, mut ctx.thread) or { 'exception' }
				}
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				if !core.is_null(args[0]) {
					st.exc_ref = args[0].ref
				}
				st.mu.unlock()
				return core.bool_value(cf_complete_with(mut vm, ctx.receiver, core.null_value(), false, emsg, mut ctx.thread))
			}),
			core.jdk_method('cancel', '(Z)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				if st.kind != .pending {
					was := st.cancelled
					st.mu.unlock()
					return core.bool_value(was)
				}
				st.kind = .exc
				st.cancelled = true
				st.exc_msg = 'cancelled'
				deps := st.deps
				st.deps = []
				st.queue.wake_all()
				st.mu.unlock()
				run_cf_deps(mut vm, deps, core.null_value(), false, 'cancelled', mut ctx.thread)
				return core.bool_value(true)
			}),
			core.jdk_method('isDone', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.kind != .pending)
			}),
			core.jdk_method('isCompletedExceptionally', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.kind == .exc)
			}),
			core.jdk_method('isCancelled', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.cancelled)
			}),
			core.jdk_method('get', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				kind, result, emsg := cf_wait(mut vm, ctx.receiver, mut ctx.thread, -1, true)!
				st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				cx := st.cancelled
				st.mu.unlock()
				return cf_finish_get(mut vm, mut ctx.thread, kind, result, emsg, cx, false)!
			}),
			core.jdk_method('get', '(JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				kind, result, emsg := cf_wait(mut vm, ctx.receiver, mut ctx.thread, ms, true)!
				st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				cx := st.cancelled
				st.mu.unlock()
				return cf_finish_get(mut vm, mut ctx.thread, kind, result, emsg, cx, false)!
			}),
			core.jdk_method('join', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				kind, result, emsg := cf_wait(mut vm, ctx.receiver, mut ctx.thread, -1, false)!
				st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				cx := st.cancelled
				st.mu.unlock()
				return cf_finish_get(mut vm, mut ctx.thread, kind, result, emsg, cx, true)!
			}),
			core.jdk_method('getNow', '(Ljava/lang/Object;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.kind == .done {
					return st.result
				}
				return args[0]
			}),
			core.jdk_method('thenApply', '(Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 0, mut ctx.thread)!
			}),
			core.jdk_method('thenAccept', '(Ljava/util/function/Consumer;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 1, mut ctx.thread)!
			}),
			core.jdk_method('thenCompose', '(Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 2, mut ctx.thread)!
			}),
			core.jdk_method('thenRun', '(Ljava/lang/Runnable;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 3, mut ctx.thread)!
			}),
			core.jdk_method('whenComplete', '(Ljava/util/function/BiConsumer;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 5, mut ctx.thread)!
			}),
			// async stage variants: completion ordering semantics match the
			// sync variants here (stages run on the completing thread);
			// result values are identical, which is what observable output
			// depends on
			core.jdk_method('thenApplyAsync', '(Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 0, mut ctx.thread)!
			}),
			core.jdk_method('thenAcceptAsync', '(Ljava/util/function/Consumer;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 1, mut ctx.thread)!
			}),
			core.jdk_method('thenRunAsync', '(Ljava/lang/Runnable;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 3, mut ctx.thread)!
			}),
			core.jdk_method('thenComposeAsync', '(Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return cf_dependent(mut vm, ctx.receiver, args[0], 2, mut ctx.thread)!
			}),
			core.jdk_method('supplyAsync', '(Ljava/util/function/Supplier;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
				_ = vm.cf_state_for(ref)
				cf_async(mut vm, ref, args[0].ref, true)
				return core.reference_value(ref)
			}),
			core.jdk_method('runAsync', '(Ljava/lang/Runnable;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
				_ = vm.cf_state_for(ref)
				cf_async(mut vm, ref, args[0].ref, false)
				return core.reference_value(ref)
			}),
			core.jdk_method('completedFuture', '(Ljava/lang/Object;)Ljava/util/concurrent/CompletableFuture;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
				_ = vm.cf_state_for(ref)
				cf_complete_with(mut vm, ref, args[0], true, '', mut ctx.thread)
				return core.reference_value(ref)
			}),
			// ---- two-source combinators (executor overloads ignore the
			// executor: stages already run detached / on the completing thread)
			core.jdk_method('thenCombine', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/BiFunction;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 0, mut ctx.thread)!
				}),
			core.jdk_method('thenCombineAsync', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/BiFunction;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 0, mut ctx.thread)!
				}),
			core.jdk_method('thenAcceptBoth', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/BiConsumer;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 1, mut ctx.thread)!
				}),
			core.jdk_method('thenAcceptBothAsync', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/BiConsumer;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 1, mut ctx.thread)!
				}),
			core.jdk_method('runAfterBoth', '(Ljava/util/concurrent/CompletionStage;Ljava/lang/Runnable;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 2, mut ctx.thread)!
				}),
			core.jdk_method('runAfterBothAsync', '(Ljava/util/concurrent/CompletionStage;Ljava/lang/Runnable;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 2, mut ctx.thread)!
				}),
			core.jdk_method('applyToEither', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 3, mut ctx.thread)!
				}),
			core.jdk_method('applyToEitherAsync', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/Function;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 3, mut ctx.thread)!
				}),
			core.jdk_method('acceptEither', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/Consumer;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 4, mut ctx.thread)!
				}),
			core.jdk_method('acceptEitherAsync', '(Ljava/util/concurrent/CompletionStage;Ljava/util/function/Consumer;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 4, mut ctx.thread)!
				}),
			core.jdk_method('runAfterEither', '(Ljava/util/concurrent/CompletionStage;Ljava/lang/Runnable;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 5, mut ctx.thread)!
				}),
			core.jdk_method('runAfterEitherAsync', '(Ljava/util/concurrent/CompletionStage;Ljava/lang/Runnable;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent_two(mut vm, [ctx.receiver, args[0].ref], args[1].ref, 5, mut ctx.thread)!
				}),
			// ---- recovery ----
			core.jdk_method('handle', '(Ljava/util/function/BiFunction;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 6, mut ctx.thread)!
				}),
			core.jdk_method('handleAsync', '(Ljava/util/function/BiFunction;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 6, mut ctx.thread)!
				}),
			core.jdk_method('handleAsync', '(Ljava/util/function/BiFunction;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 6, mut ctx.thread)!
				}),
			core.jdk_method('exceptionally', '(Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 7, mut ctx.thread)!
				}),
			core.jdk_method('exceptionallyAsync', '(Ljava/util/function/Function;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 7, mut ctx.thread)!
				}),
			core.jdk_method('exceptionallyAsync', '(Ljava/util/function/Function;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 7, mut ctx.thread)!
				}),
			core.jdk_method('whenCompleteAsync', '(Ljava/util/function/BiConsumer;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 5, mut ctx.thread)!
				}),
			core.jdk_method('whenCompleteAsync', '(Ljava/util/function/BiConsumer;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 5, mut ctx.thread)!
				}),
			// ---- n-ary ----
			core.jdk_method('allOf', '([Ljava/util/concurrent/CompletableFuture;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					srcs := cf_of_sources(mut vm, args[0])!
					return cf_dependent_two(mut vm, srcs, core.null_ref, 6, mut ctx.thread)!
				}),
			core.jdk_method('anyOf', '([Ljava/util/concurrent/CompletableFuture;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					srcs := cf_of_sources(mut vm, args[0])!
					return cf_dependent_two(mut vm, srcs, core.null_ref, 7, mut ctx.thread)!
				}),
			// ---- timeouts ----
			core.jdk_method('orTimeout', '(JLjava/util/concurrent/TimeUnit;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
					cf_timer(mut vm, ctx.receiver, ms, core.null_value(), true)
					return core.reference_value(ctx.receiver)
				}),
			core.jdk_method('completeOnTimeout', '(Ljava/lang/Object;JLjava/util/concurrent/TimeUnit;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					ms := timeunit_to_ms(mut vm, args[1].i, args[2].ref)!
					cf_timer(mut vm, ctx.receiver, ms, args[0], false)
					return core.reference_value(ctx.receiver)
				}),
			core.jdk_method('minimalCompletionStage', '()Ljava/util/concurrent/CompletionStage;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					return core.reference_value(ctx.receiver)
				}),
			// executor-parameterized variants of existing stages (executor ignored)
			core.jdk_method('thenApplyAsync', '(Ljava/util/function/Function;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 0, mut ctx.thread)!
				}),
			core.jdk_method('thenAcceptAsync', '(Ljava/util/function/Consumer;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 1, mut ctx.thread)!
				}),
			core.jdk_method('thenRunAsync', '(Ljava/lang/Runnable;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 3, mut ctx.thread)!
				}),
			core.jdk_method('thenComposeAsync', '(Ljava/util/function/Function;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					return cf_dependent(mut vm, ctx.receiver, args[0], 2, mut ctx.thread)!
				}),
			core.jdk_method('supplyAsync', '(Ljava/util/function/Supplier;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					ref := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
					_ = vm.cf_state_for(ref)
					cf_async(mut vm, ref, args[0].ref, true)
					return core.reference_value(ref)
				}),
			core.jdk_method('runAsync', '(Ljava/lang/Runnable;Ljava/util/concurrent/Executor;)Ljava/util/concurrent/CompletableFuture;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					ref := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
					_ = vm.cf_state_for(ref)
					cf_async(mut vm, ref, args[0].ref, false)
					return core.reference_value(ref)
				}),
		]
	)
	register_completion_stage_aliases(mut vm)
	register_future_task(mut vm)
}

// --------------------------------------------------------------------------
// FutureTask
// --------------------------------------------------------------------------

fn register_future_task(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/util/concurrent/Callable', []string{}))
	vm.register_jdk_class(
		name:    'java/util/concurrent/FutureTask'
		super_c: 'java/lang/Object'
		ifaces:  ['java/util/concurrent/Future', 'java/lang/Runnable']
		methods: [
			core.jdk_method('<init>', '(Ljava/util/concurrent/Callable;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ft := vm.ft_state_for(ctx.receiver)
				ft.callable = args[0].ref
				_ = vm.cf_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/lang/Runnable;Ljava/lang/Object;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ft := vm.ft_state_for(ctx.receiver)
				ft.runnable = args[0].ref
				ft.value = args[1]
				_ = vm.cf_state_for(ctx.receiver)
				return core.void_value()
			}),
			core.jdk_method('run', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut ft := vm.ft_state_for(ctx.receiver)
				ft.mu.lock()
				if ft.ran {
					ft.mu.unlock()
					return core.void_value()
				}
				ft.ran = true
				callable := ft.callable
				runnable := ft.runnable
				fixed := ft.value
				ft.mu.unlock()
				mut r := fixed
				mut ok := true
				mut emsg := ''
				if callable.id != 0 {
					o := vm.heap(callable)!
					r = vm.invoke_virtual_dispatch(callable, o.class_name, none, 'call', '()Ljava/lang/Object;', [], mut ctx.thread) or {
						ok = false
						emsg = '${err}'
						core.null_value()
					}
				} else if runnable.id != 0 {
					call_runnable(mut vm, runnable, mut ctx.thread) or {
						ok = false
						emsg = '${err}'
					}
				}
				cf_complete_with(mut vm, ctx.receiver, r, ok, emsg, mut ctx.thread)
				return core.void_value()
			}),
			core.jdk_method('get', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				kind, result, emsg := cf_wait(mut vm, ctx.receiver, mut ctx.thread, -1, true)!
				st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				cx := st.cancelled
				st.mu.unlock()
				return cf_finish_get(mut vm, mut ctx.thread, kind, result, emsg, cx, false)!
			}),
			core.jdk_method('get', '(JLjava/util/concurrent/TimeUnit;)Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, args[1].ref)!
				kind, result, emsg := cf_wait(mut vm, ctx.receiver, mut ctx.thread, ms, true)!
				st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				cx := st.cancelled
				st.mu.unlock()
				return cf_finish_get(mut vm, mut ctx.thread, kind, result, emsg, cx, false)!
			}),
			core.jdk_method('cancel', '(Z)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				if st.kind != .pending {
					was := st.cancelled
					st.mu.unlock()
					return core.bool_value(was)
				}
				st.kind = .exc
				st.cancelled = true
				st.exc_msg = 'cancelled'
				st.queue.wake_all()
				st.mu.unlock()
				return core.bool_value(true)
			}),
			core.jdk_method('isDone', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.kind != .pending)
			}),
			core.jdk_method('isCancelled', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.cf_state_for(ctx.receiver)
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.bool_value(st.cancelled)
			}),
		]
	)
}

// cf_stage_kind_fn builds the single-source dependent-stage native for a
// dep kind (shared by the CompletableFuture and CompletionStage descriptor
// families).
fn cf_stage_kind_fn(kind int) core.NativeFn {
	return fn [kind] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
		return cf_dependent(mut vm, ctx.receiver, args[0], kind, mut ctx.thread)!
	}
}

// cf_combo_stage_fn builds a two-source combo native (source at src_idx,
// lambda at src_idx+1).
fn cf_combo_stage_fn(kind int, src_idx int) core.NativeFn {
	return fn [kind, src_idx] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
		return cf_dependent_two(mut vm, [ctx.receiver, args[src_idx].ref], args[src_idx + 1].ref, kind, mut ctx.thread)!
	}
}

// register_completion_stage_aliases registers the CompletionStage-returning
// descriptor family of every instance stage on CompletableFuture: javac
// emits invokeinterface CompletionStage.x(...) with CompletionStage returns
// when the static type is the interface.
fn register_completion_stage_aliases(mut vm core.Vm) {
	cs := 'Ljava/util/concurrent/CompletionStage;'
	fns := 'Ljava/util/function/Function;'
	cons := 'Ljava/util/function/Consumer;'
	bifn := 'Ljava/util/function/BiFunction;'
	bicons := 'Ljava/util/function/BiConsumer;'
	run := 'Ljava/lang/Runnable;'
	exe := 'Ljava/util/concurrent/Executor;'
	single := [
		['thenApply', fns, '0'],
		['thenApplyAsync', fns, '0'],
		['thenApplyAsync', fns + exe, '0'],
		['thenAccept', cons, '1'],
		['thenAcceptAsync', cons, '1'],
		['thenAcceptAsync', cons + exe, '1'],
		['thenRun', run, '3'],
		['thenRunAsync', run, '3'],
		['thenRunAsync', run + exe, '3'],
		['thenCompose', fns, '2'],
		['thenComposeAsync', fns, '2'],
		['thenComposeAsync', fns + exe, '2'],
		['whenComplete', bicons, '5'],
		['whenCompleteAsync', bicons, '5'],
		['whenCompleteAsync', bicons + exe, '5'],
		['handle', bifn, '6'],
		['handleAsync', bifn, '6'],
		['handleAsync', bifn + exe, '6'],
		['exceptionally', fns, '7'],
		['exceptionallyAsync', fns, '7'],
		['exceptionallyAsync', fns + exe, '7'],
	]
	for s in single {
		desc := '(' + s[1] + ')' + cs
		vm.register_native('java/util/concurrent/CompletableFuture', s[0], desc, cf_stage_kind_fn(s[2].int()))
	}
	both := [
		['thenCombine', bifn, '0'],
		['thenCombineAsync', bifn + exe, '0'],
		['thenAcceptBoth', bicons, '1'],
		['thenAcceptBothAsync', bicons + exe, '1'],
		['runAfterBoth', run, '2'],
		['runAfterBothAsync', run + exe, '2'],
		['applyToEither', fns, '3'],
		['applyToEitherAsync', fns + exe, '3'],
		['acceptEither', cons, '4'],
		['acceptEitherAsync', cons + exe, '4'],
		['runAfterEither', run, '5'],
		['runAfterEitherAsync', run + exe, '5'],
	]
	for b in both {
		desc := '(' + cs + b[1] + ')' + cs
		vm.register_native('java/util/concurrent/CompletableFuture', b[0], desc, cf_combo_stage_fn(b[2].int(), 1))
	}
	vm.register_native('java/util/concurrent/CompletableFuture', 'toCompletableFuture', '()Ljava/util/concurrent/CompletableFuture;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.reference_value(ctx.receiver)
		})
}

// cf_dependent_two creates a target CF fed by two/n sources via a ComboState
// (kind: 0 combine, 1 acceptBoth, 2 runAfterBoth, 3 applyToEither,
// 4 acceptEither, 5 runAfterEither, 6 allOf, 7 anyOf).
fn cf_dependent_two(mut vm core.Vm, sources []core.ObjectRef, lam core.ObjectRef, kind int, mut ts &core.ThreadState) !core.JavaValue {
	target := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
	_ = vm.cf_state_for(target)
	_ = vm.combo_state_for(target, kind, target, lam, sources.len)
	for i, s in sources {
		cf_combo_dep(mut vm, s, target.id, i, mut ts)
	}
	return core.reference_value(target)
}

// cf_timer arms a detached one-shot timer that completes cf after ms:
// exceptional (orTimeout) or with timeout_val (completeOnTimeout).
fn cf_timer(mut vm core.Vm, cf_ref core.ObjectRef, ms i64, timeout_val core.JavaValue, as_exc bool) {
	tref := vm.alloc_instance('java/lang/Thread', 0) or { return }
	worker := vm.new_thread_state(tref) or { return }
	the_vm := vm
	cf := cf_ref
	tid := worker.id
	delay := ms
	t := timeout_val
	exc := as_exc
	spawn fn [the_vm, cf, tid, delay, t, exc] () {
		mut vm := the_vm
		time.sleep(time.Duration(delay) * time.millisecond)
		mut ts := vm.juc_thread_by_id(tid) or { return }
		if exc {
			cf_complete_with(mut vm, cf, core.null_value(), false, 'timeout', mut ts)
		} else {
			cf_complete_with(mut vm, cf, t, true, '', mut ts)
		}
		vm.juc_finish_thread(tid)
	}()
}

// cf_of_sources extracts the source CF refs from a CompletableFuture[] arg.
fn cf_of_sources(mut vm core.Vm, arg core.JavaValue) ![]core.ObjectRef {
	mut out := []core.ObjectRef{}
	if core.is_null(arg) {
		return out
	}
	ao := vm.heap(arg.ref)!
	for e in ao.arr {
		if !core.is_null(e) {
			out << e.ref
		}
	}
	return out
}

// cf_dependent registers a dependent stage. If the source is already done,
// the stage runs immediately (inline).
fn cf_dependent(mut vm core.Vm, src core.ObjectRef, lam core.JavaValue, kind int, mut ts &core.ThreadState) !core.JavaValue {
	target := vm.alloc_instance('java/util/concurrent/CompletableFuture', 0)!
	_ = vm.cf_state_for(target)
	mut st := vm.cf_state_for(src)
	st.mu.lock()
	if st.kind == .pending {
		st.deps << core.CFDep{ target_ref: target, lam: lam.ref, kind: kind, src_ref: src }
		st.mu.unlock()
		return core.reference_value(target)
	}
	k := st.kind
	result := st.result
	emsg := st.exc_msg
	st.mu.unlock()
	dep := core.CFDep{ target_ref: target, lam: lam.ref, kind: kind, src_ref: src }
	if k == .done {
		run_cf_deps(mut vm, [dep], result, true, '', mut ts)
	} else {
		run_cf_deps(mut vm, [dep], core.null_value(), false, emsg, mut ts)
	}
	return core.reference_value(target)
}

// --------------------------------------------------------------------------
// TimeUnit (enum via registry machinery)
// --------------------------------------------------------------------------

fn register_timeunit(mut vm core.Vm) {
	vm.register_jdk_class(
		name:       'java/util/concurrent/TimeUnit'
		super_c:    'java/lang/Enum'
		enum_names: ['NANOSECONDS', 'MICROSECONDS', 'MILLISECONDS', 'SECONDS', 'MINUTES', 'HOURS', 'DAYS']
		methods: [
			core.jdk_method('sleep', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ms := timeunit_to_ms(mut vm, args[0].i, ctx.receiver)!
				vm.thread_sleep(mut ctx.thread, ms) or { return err }
				return core.void_value()
			}),
			core.jdk_method('toNanos', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f)
			}),
			core.jdk_method('toMicros', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f / i64(1_000))
			}),
			core.jdk_method('toMillis', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f / i64(1_000_000))
			}),
			core.jdk_method('toSeconds', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f / i64(1_000_000_000))
			}),
			core.jdk_method('toMinutes', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f / i64(60_000_000_000))
			}),
			core.jdk_method('toHours', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f / i64(3_600_000_000_000))
			}),
			core.jdk_method('toDays', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * f / i64(86_400_000_000_000))
			}),
			core.jdk_method('convert', '(JLjava/util/concurrent/TimeUnit;)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				src_f := timeunit_nanos_factor(mut vm, args[1].ref)!
				dst_f := timeunit_nanos_factor(mut vm, ctx.receiver)!
				return core.long_value(args[0].i * src_f / dst_f)
			}),
		]
	)
}

fn register_juc_exceptions(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/ExecutionException', 'java/lang/Exception'))
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/TimeoutException', 'java/lang/Exception'))
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/CancellationException', 'java/lang/IllegalStateException'))
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/CompletionException', 'java/lang/RuntimeException'))
	vm.register_jdk_class(core.jdk_class('java/util/concurrent/RejectedExecutionException', 'java/lang/RuntimeException'))
}
