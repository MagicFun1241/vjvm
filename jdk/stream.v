module jdk

import vjvm.core

// java.util.stream: lazy pipelines (source + stage chain; terminals drive a
// single pass with short-circuit), Optional family, and Collectors. Element
// values stay raw JavaValues, so primitive streams never box in the pipeline.
// Every user callback runs through invoke_virtual_dispatch, whose lambda
// fallback reaches LambdaMetafactory closures directly.

// --------------------------------------------------------------------------
// Shapes
// --------------------------------------------------------------------------

pub fn register_stream(mut vm core.Vm) {
	for s in ['java/util/stream/Stream', 'java/util/stream/IntStream', 'java/util/stream/LongStream',
		'java/util/stream/DoubleStream', 'java/util/stream/Collector', 'java/util/stream/Collectors'] {
		vm.register_jdk_class(core.jdk_class(s, 'java/lang/Object'))
	}
	vm.register_jdk_class(
		name:    'java/util/stream/CollectorImpl'
		super_c: 'java/lang/Object'
		fields:  [
			core.jdk_field('supplier', 'Ljava/lang/Object;'),
			core.jdk_field('accumulator', 'Ljava/lang/Object;'),
			core.jdk_field('combiner', 'Ljava/lang/Object;'),
			core.jdk_field('finisher', 'Ljava/lang/Object;'),
		]
	)
	vm.register_jdk_class(
		name:    'java/util/Optional'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('value', 'Ljava/lang/Object;'), core.jdk_field('present', 'Z')]
	)
	for o in [['java/util/OptionalInt', 'I'], ['java/util/OptionalLong', 'J'],
		['java/util/OptionalDouble', 'D']] {
		vm.register_jdk_class(
			name:    o[0]
			super_c: 'java/lang/Object'
			fields:  [core.jdk_field('value', o[1]), core.jdk_field('present', 'Z')]
		)
	}
	register_stream_natives(mut vm)
	register_optional_natives(mut vm)
	register_collector_natives(mut vm)
}

// --------------------------------------------------------------------------
// Stream construction helpers
// --------------------------------------------------------------------------

const stream_class_for_kind = {
	core.StreamKind.ref:     'java/util/stream/Stream'
	core.StreamKind.int_:    'java/util/stream/IntStream'
	core.StreamKind.long_:   'java/util/stream/LongStream'
	core.StreamKind.double_: 'java/util/stream/DoubleStream'
}

// stream_alloc allocates a stream instance carrying the given state.
fn stream_alloc(mut vm core.Vm, data core.StreamData) !core.JavaValue {
	cls := stream_class_for_kind[data.kind] or { 'java/util/stream/Stream' }
	ref := vm.alloc_instance(cls, 0)!
	mut heap_data := &core.StreamData{
		kind:   data.kind
		src:    data.src
		list:   data.list.clone()
		seed:   data.seed
		lam:    data.lam
		lo:     data.lo
		hi:     data.hi
		stages: data.stages.clone()
	}
	vm.inner.streams[ref.id] = heap_data
	return core.reference_value(ref)
}

// stream_state reads (and unboxes) the StreamData behind a stream instance.
fn stream_state(mut vm core.Vm, v core.JavaValue) !&core.StreamData {
	sd := vm.inner.streams[v.ref.id] or {
		return core.VmError{ kind: .runtime, message: 'not a stream instance', offset: -1 }
	}
	if sd.magic != 0xC0FFEE1234 {
	}
	return sd
}

// stream_stage clones the state and appends one intermediate stage, returning
// a NEW stream instance (lazy: nothing runs here).
fn stream_stage(mut vm core.Vm, v core.JavaValue, kind core.StageKind, lam core.ObjectRef, a i64, b i64, kind_override core.StreamKind) !core.JavaValue {
	src := stream_state(mut vm, v)!
	mut d := core.StreamData{
		kind: if kind_override != core.StreamKind.ref { kind_override } else { src.kind }
		src:  src.src
		list: src.list.clone()
		seed: src.seed
		lam:  src.lam
		lo:   src.lo
		hi:   src.hi
	}
	d.stages << src.stages
	d.stages << core.StreamStage{ kind: kind, lam: lam, a: a, b: b }
	return stream_alloc(mut vm, d)
}

// --------------------------------------------------------------------------
// Sources
// --------------------------------------------------------------------------

fn register_stream_natives(mut vm core.Vm) {
	s := 'java/util/stream/Stream'
	vm.register_native(s, 'of', '(Ljava/lang/Object;)Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .ref, src: .list, list: [args[0]]! }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native(s, 'of', '([Ljava/lang/Object;)Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut items := []core.JavaValue{}
			if !core.is_null(args[0]) {
				ao := vm.heap(args[0].ref)!
				for v in ao.arr {
					items << v
				}
			}
			mut d := core.StreamData{ kind: .ref, src: .list, list: items }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native(s, 'empty', '()Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .ref, src: .empty }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native(s, 'iterate', '(Ljava/lang/Object;Ljava/util/function/UnaryOperator;)Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .ref, src: .iterate, seed: args[0], lam: args[1].ref, lo: 0, hi: -1 }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native(s, 'generate', '(Ljava/util/function/Supplier;)Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .ref, src: .generate, lam: args[0].ref, lo: 0, hi: -1 }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native(s, 'concat', '(Ljava/util/stream/Stream;Ljava/util/stream/Stream;)Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			// eager: drain both inputs into one list source
			mut ts := ctx.thread
			mut items := []core.JavaValue{}
			drain_stream(mut vm, args[0], mut ts, mut items)!
			drain_stream(mut vm, args[1], mut ts, mut items)!
			mut d := core.StreamData{ kind: .ref, src: .list, list: items }
			return stream_alloc(mut vm, d)!
		})
	register_stream_intermediate(mut vm, s, core.StreamKind.ref)
	register_stream_intermediate(mut vm, 'java/util/stream/IntStream', core.StreamKind.int_)
	register_stream_intermediate(mut vm, 'java/util/stream/LongStream', core.StreamKind.long_)
	register_int_stream_natives(mut vm, 'java/util/stream/IntStream', core.StreamKind.int_)
	register_int_stream_natives(mut vm, 'java/util/stream/LongStream', core.StreamKind.long_)
	register_double_stream_natives(mut vm)
	register_stream_terminals(mut vm, s, core.StreamKind.ref)
	register_int_terminals(mut vm, 'java/util/stream/IntStream', core.StreamKind.int_)
	register_int_terminals(mut vm, 'java/util/stream/LongStream', core.StreamKind.long_)
	register_double_terminals(mut vm)
	register_array_stream_factories(mut vm)
	register_collection_streams(mut vm)
	register_summary_shapes(mut vm)
}

// drain_stream eagerly materializes a stream's elements (used by concat).
fn drain_stream(mut vm core.Vm, v core.JavaValue, mut ts &core.ThreadState, mut items []core.JavaValue) ! {
	sd := stream_state(mut vm, v)!
	elems := run_stream_elements(mut vm, sd, mut ts, -1)!
	items << elems
}

// --------------------------------------------------------------------------
// Callback helpers (desc is forgiving: the lambda fallback matches closures)
// --------------------------------------------------------------------------

fn call_test(mut vm core.Vm, lam core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState) !bool {
	o := vm.heap(lam)!
	r := vm.invoke_virtual_dispatch(lam, o.class_name, none, 'test', '(Ljava/lang/Object;)Z', [v], mut ts)!
	return r.i != 0
}

fn call_apply(mut vm core.Vm, lam core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState) !core.JavaValue {
	o := vm.heap(lam)!
	return vm.invoke_virtual_dispatch(lam, o.class_name, none, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [v], mut ts)!
}

fn call_accept(mut vm core.Vm, lam core.ObjectRef, v core.JavaValue, mut ts &core.ThreadState) ! {
	o := vm.heap(lam)!
	vm.invoke_virtual_dispatch(lam, o.class_name, none, 'accept', '(Ljava/lang/Object;)V', [v], mut ts)!
}

fn call_apply_int(mut vm core.Vm, lam core.ObjectRef, v core.JavaValue, sam string, mut ts &core.ThreadState) !core.JavaValue {
	o := vm.heap(lam)!
	return vm.invoke_virtual_dispatch(lam, o.class_name, none, sam, '(I)I', [v], mut ts)!
}

fn call_apply_obj_int(mut vm core.Vm, lam core.ObjectRef, v core.JavaValue, sam string, mut ts &core.ThreadState) !core.JavaValue {
	o := vm.heap(lam)!
	return vm.invoke_virtual_dispatch(lam, o.class_name, none, sam, '(Ljava/lang/Object;)I', [v], mut ts)!
}

fn call_get(mut vm core.Vm, lam core.ObjectRef, mut ts &core.ThreadState) !core.JavaValue {
	o := vm.heap(lam)!
	return vm.invoke_virtual_dispatch(lam, o.class_name, none, 'get', '()Ljava/lang/Object;', [], mut ts)!
}

fn call_compare(mut vm core.Vm, lam core.ObjectRef, a core.JavaValue, b core.JavaValue, mut ts &core.ThreadState) !i64 {
	o := vm.heap(lam)!
	r := vm.invoke_virtual_dispatch(lam, o.class_name, none, 'compare', '(Ljava/lang/Object;Ljava/lang/Object;)I', [
		a,
		b,
	], mut ts)!
	return r.i
}

// --------------------------------------------------------------------------
// Intermediate stages (lazy — each returns a fresh stream with +1 stage)
// --------------------------------------------------------------------------

fn register_stream_intermediate(mut vm core.Vm, cls string, sk core.StreamKind) {
	mut fd := '(Ljava/util/function/Predicate;)Ljava/util/stream/Stream;'
	mut pd := '(Ljava/util/function/Consumer;)Ljava/util/stream/Stream;'
	if sk == core.StreamKind.int_ {
		fd = '(Ljava/util/function/IntPredicate;)Ljava/util/stream/IntStream;'
		pd = '(Ljava/util/function/IntConsumer;)Ljava/util/stream/IntStream;'
	} else if sk == core.StreamKind.long_ {
		fd = '(Ljava/util/function/LongPredicate;)Ljava/util/stream/LongStream;'
		pd = '(Ljava/util/function/LongConsumer;)Ljava/util/stream/LongStream;'
	} else if sk == core.StreamKind.double_ {
		fd = '(Ljava/util/function/DoublePredicate;)Ljava/util/stream/DoubleStream;'
		pd = '(Ljava/util/function/DoubleConsumer;)Ljava/util/stream/DoubleStream;'
	}
	vm.register_native(cls, 'filter', fd,
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .filter, args[0].ref, 0, 0, core.StreamKind.ref)!
		})
	vm.register_native(cls, 'peek', pd,
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .peek, args[0].ref, 0, 0, core.StreamKind.ref)!
		})
	for st in ['limit', 'skip'] {
		sn := st
		vm.register_native(cls, sn, '(J)' + ret_stream(cls),
			fn [sn] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				kind := if sn == 'limit' { core.StageKind.limit } else { core.StageKind.skip }
				return stream_stage(mut vm, core.reference_value(ctx.receiver), kind, core.null_ref, args[0].i, 0, core.StreamKind.ref)!
			})
	}
	for st in ['takeWhile', 'dropWhile'] {
		sn := st
		vm.register_native(cls, sn, fd,
			fn [sn] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				kind := if sn == 'takeWhile' {
					core.StageKind.take_while
				} else {
					core.StageKind.drop_while
				}
				return stream_stage(mut vm, core.reference_value(ctx.receiver), kind, args[0].ref, 0, 0, core.StreamKind.ref)!
			})
	}
	vm.register_native(cls, 'distinct', '()' + ret_stream(cls),
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .distinct, core.null_ref, 0, 0, core.StreamKind.ref)!
		})
	vm.register_native(cls, 'sorted', '()' + ret_stream(cls),
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .sorted, core.null_ref, 0, 0, core.StreamKind.ref)!
		})
	if sk == core.StreamKind.ref {
		vm.register_native(cls, 'sorted', '(Ljava/util/Comparator;)Ljava/util/stream/Stream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .sorted_cmp, args[0].ref, 0, 0, core.StreamKind.ref)!
			})
		vm.register_native(cls, 'flatMap', '(Ljava/util/function/Function;)Ljava/util/stream/Stream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .flat_map, args[0].ref, 0, 0, core.StreamKind.ref)!
			})
		vm.register_native(cls, 'mapToInt', '(Ljava/util/function/ToIntFunction;)Ljava/util/stream/IntStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .map_to, args[0].ref, 0, 0, core.StreamKind.int_)!
			})
		vm.register_native(cls, 'mapToLong', '(Ljava/util/function/ToLongFunction;)Ljava/util/stream/LongStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .map_to, args[0].ref, 0, 0, core.StreamKind.long_)!
			})
		vm.register_native(cls, 'mapToDouble', '(Ljava/util/function/ToDoubleFunction;)Ljava/util/stream/DoubleStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .map_to, args[0].ref, 0, 0, core.StreamKind.double_)!
			})
		vm.register_native(cls, 'map', '(Ljava/util/function/Function;)Ljava/util/stream/Stream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .map, args[0].ref, 0, 0, core.StreamKind.ref)!
			})
	}
	if sk == core.StreamKind.int_ {
		vm.register_native(cls, 'map', '(Ljava/util/function/IntUnaryOperator;)Ljava/util/stream/IntStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .map, args[0].ref, 0, 0, core.StreamKind.int_)!
			})
		vm.register_native(cls, 'boxed', '()Ljava/util/stream/Stream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .boxed, core.null_ref, 0, 0, core.StreamKind.ref)!
			})
		vm.register_native(cls, 'mapToObj', '(Ljava/util/function/IntFunction;)Ljava/util/stream/Stream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .map, args[0].ref, 0, 0, core.StreamKind.ref)!
			})
	}
	if sk == core.StreamKind.long_ {
		vm.register_native(cls, 'boxed', '()Ljava/util/stream/Stream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_stage(mut vm, core.reference_value(ctx.receiver), .boxed, core.null_ref, 0, 0, core.StreamKind.ref)!
			})
	}
}

fn ret_stream(cls string) string {
	return 'L' + cls + ';'
}

// register_int_stream_natives registers the primitive-specific sources.
fn register_int_stream_natives(mut vm core.Vm, cls string, sk core.StreamKind) {
	of_desc := if sk == core.StreamKind.int_ {
		'([I)Ljava/util/stream/IntStream;'
	} else {
		'([J)Ljava/util/stream/LongStream;'
	}
	vm.register_native(cls, 'of', of_desc,
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut items := []core.JavaValue{}
			if !core.is_null(args[0]) {
				ao := vm.heap(args[0].ref)!
				for v in ao.arr {
					items << v
				}
			}
			mut d := core.StreamData{ kind: sk, src: .list, list: items }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native(cls, 'empty', '()' + ret_stream(cls),
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: sk, src: .empty }
			return stream_alloc(mut vm, d)!
		})
	if sk == core.StreamKind.int_ {
		vm.register_native(cls, 'range', '(II)Ljava/util/stream/IntStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut d := core.StreamData{ kind: .int_, src: .range, lo: args[0].i, hi: args[1].i }
				return stream_alloc(mut vm, d)!
			})
		vm.register_native(cls, 'rangeClosed', '(II)Ljava/util/stream/IntStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut d := core.StreamData{ kind: .int_, src: .range_closed, lo: args[0].i, hi: args[1].i }
				return stream_alloc(mut vm, d)!
			})
	}
	if sk == core.StreamKind.long_ {
		vm.register_native(cls, 'range', '(JJ)Ljava/util/stream/LongStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut d := core.StreamData{ kind: .long_, src: .range, lo: args[0].i, hi: args[1].i }
				return stream_alloc(mut vm, d)!
			})
		vm.register_native(cls, 'rangeClosed', '(JJ)Ljava/util/stream/LongStream;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut d := core.StreamData{ kind: .long_, src: .range_closed, lo: args[0].i, hi: args[1].i }
				return stream_alloc(mut vm, d)!
			})
	}
}

fn register_double_stream_natives(mut vm core.Vm) {
	vm.register_native('java/util/stream/DoubleStream', 'of', '(D)Ljava/util/stream/DoubleStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .double_, src: .list, list: [args[0]]! }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native('java/util/stream/DoubleStream', 'empty', '()Ljava/util/stream/DoubleStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .double_, src: .empty }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native('java/util/stream/DoubleStream', 'filter', '(Ljava/util/function/DoublePredicate;)Ljava/util/stream/DoubleStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .filter, args[0].ref, 0, 0, core.StreamKind.ref)!
		})
	vm.register_native('java/util/stream/DoubleStream', 'boxed', '()Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .boxed, core.null_ref, 0, 0, core.StreamKind.ref)!
		})
	vm.register_native('java/util/stream/DoubleStream', 'limit', '(J)Ljava/util/stream/DoubleStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .limit, core.null_ref, args[0].i, 0, core.StreamKind.ref)!
		})
	vm.register_native('java/util/stream/DoubleStream', 'skip', '(J)Ljava/util/stream/DoubleStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_stage(mut vm, core.reference_value(ctx.receiver), .skip, core.null_ref, args[0].i, 0, core.StreamKind.ref)!
		})
}

// register_array_stream_factories adds Arrays.stream overloads.
fn register_array_stream_factories(mut vm core.Vm) {
	factories := [
		ArrStream{ desc: '([Ljava/lang/Object;)Ljava/util/stream/Stream;', kind: core.StreamKind.ref },
		ArrStream{ desc: '([I)Ljava/util/stream/IntStream;', kind: core.StreamKind.int_ },
		ArrStream{ desc: '([J)Ljava/util/stream/LongStream;', kind: core.StreamKind.long_ },
		ArrStream{ desc: '([D)Ljava/util/stream/DoubleStream;', kind: core.StreamKind.double_ },
	]
	for f in factories {
		vm.register_native('java/util/Arrays', 'stream', f.desc,
			fn [f] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut items := []core.JavaValue{}
				if !core.is_null(args[0]) {
					ao := vm.heap(args[0].ref)!
					for v in ao.arr {
						items << v
					}
				}
				mut d := core.StreamData{ kind: f.kind, src: .list, list: items }
				return stream_alloc(mut vm, d)!
			})
	}
}

struct ArrStream {
	desc string
	kind core.StreamKind
}

// --------------------------------------------------------------------------
// Lazy driver
// --------------------------------------------------------------------------

struct StreamRun {
mut:
	cur    []core.JavaValue
	stop   bool
	seen   []string // distinct keys
	scount []i64    // per-stage counters (skip remaining / limit remaining)
	ttaken []bool   // take/drop_while state transitions
}

// stream_distinct_key encodes an element for distinct (primitives by value;
// references by Java equals over accumulated members).
fn stream_distinct_key(mut vm core.Vm, v core.JavaValue, mut ts &core.ThreadState) !string {
	if v.kind != .reference {
		return 'p${int(v.kind)}:${v.i}'
	}
	o := vm.heap(v.ref)!
	if o.kind == .string {
		return 's' + core.units_key(o.units)
	}
	h := vm.java_hash_value('Ljava/lang/Object;', v, mut ts)!
	return 'r${h}'
}

fn stream_seen(mut vm core.Vm, mut seen []string, v core.JavaValue, mut ts &core.ThreadState) !bool {
	key := stream_distinct_key(mut vm, v, mut ts) or { return err }
	if key in seen {
		return false
	}
	seen << key
	return true
}

// stream_chain applies stages[from..end] to one element, appending emitted
// values to run.cur. Returns when the element is consumed or the pipeline
// short-circuits (run.stop).
fn stream_chain(mut vm core.Vm, stages []core.StreamStage, mut cur []core.JavaValue, mut seen []string, mut scount []i64, mut ttaken []bool, mut elem ?core.JavaValue, mut ts &core.ThreadState) !bool {
	mut stop := false
	mut have := true
	for k in 0 .. stages.len {
		if stop {
			return true
		}
		if !have {
			return false // element filtered out earlier
		}
		e := elem or { core.null_value() }
		st := stages[k]
		match st.kind {
			.filter {
				keep := call_test(mut vm, st.lam, e, mut ts)!
				if !keep {
					return false
				}
			}
			.map, .map_to {
				elem = call_apply(mut vm, st.lam, e, mut ts)!
			}
			.peek {
				call_accept(mut vm, st.lam, e, mut ts)!
			}
			.take_while {
				if ttaken[k] {
					stop = true
					return stop
				}
				if !call_test(mut vm, st.lam, e, mut ts)! {
					ttaken[k] = true
					stop = true
					return stop
				}
			}
			.drop_while {
				if !ttaken[k] {
					if call_test(mut vm, st.lam, e, mut ts)! {
						return false // still dropping
					}
					ttaken[k] = true
				}
			}
			.limit {
				if scount[k] <= 0 {
					stop = true
					return stop
				}
				scount[k]--
			}
			.skip {
				if scount[k] > 0 {
					scount[k]--
					return false
				}
			}
			.boxed {
				if e.kind != .reference {
					elem = alloc_box(mut vm, stream_box_class_elem(e), e)!
				}
			}
			.distinct {
				keep := stream_seen(mut vm, mut seen, e, mut ts)!
				if !keep {
					return false
				}
			}
			.flat_map {
				inner := call_apply(mut vm, st.lam, e, mut ts)!
				if core.is_null(inner) {
					return false
				}
				isd := stream_state(mut vm, inner)!
				inner_elems := run_stream_elements(mut vm, isd, mut ts, -1)!
				for ie in inner_elems {
					cur << ie
				}
				return false // element fully consumed
			}
			.sorted, .sorted_cmp {
				// handled by segment split; a sorted stage here means the
				// caller passed it per-element — emit as-is (defensive)
				cur << e
				return false
			}
		}
	}
	if have {
		if ev := elem {
			cur << ev
		}
	}
	return stop
}

fn stream_box_class(kind core.StreamKind) string {
	return match kind {
		.int_ { 'java/lang/Integer' }
		.long_ { 'java/lang/Long' }
		.double_ { 'java/lang/Double' }
		else { 'java/lang/Object' }
	}
}

fn stream_box_class_elem(e core.JavaValue) string {
	return match e.kind {
		.int, .short, .byte, .boolean { 'java/lang/Integer' }
		.char { 'java/lang/Character' }
		.long { 'java/lang/Long' }
		.double { 'java/lang/Double' }
		.float { 'java/lang/Float' }
		else { 'java/lang/Object' }
	}
}

// stream_sorted sorts a segment with natural compareTo or a Comparator.
fn stream_sorted(mut vm core.Vm, mut items []core.JavaValue, cmp core.ObjectRef, mut ts &core.ThreadState) ! {
	for i := 1; i < items.len; i++ {
		mut j := i
		for j > 0 {
			less := if cmp != core.null_ref {
				c := call_compare(mut vm, cmp, items[j], items[j - 1], mut ts)!
				c < 0
			} else {
				oa := vm.heap(items[j].ref)!
				r := vm.invoke_virtual_dispatch(items[j].ref, oa.class_name, none, 'compareTo', '(Ljava/lang/Object;)I', [items[j - 1]], mut ts)!
				r.i < 0
			}
			if !less {
				break
			}
			items[j], items[j - 1] = items[j - 1], items[j]
			j--
		}
	}
}

// run_stream_elements materializes the whole pipeline (sorted stages force
// full materialization; terminals that short-circuit use stream_pull).
fn stream_pull(mut vm core.Vm, stages []core.StreamStage, sd &core.StreamData, mut cur []core.JavaValue, mut seen []string, mut scount []i64, mut ttaken []bool, max i64, mut ts &core.ThreadState) !bool {
	mut cursor := sd.lo
	mut seed_val := sd.seed
	for {
		if max >= 0 && i64(cur.len) >= max {
			return false
		}
		mut e := core.JavaValue{ kind: .void }
		match sd.src {
			.list {
				if cursor >= i64(sd.list.len) {
					return false
				}
				e = sd.list[int(cursor)]
			}
			.range, .range_closed {
				limit := sd.hi + if sd.src == .range_closed { 1 } else { 0 }
				if cursor >= limit {
					return false
				}
				e = match sd.kind {
					.long_ { core.long_value(cursor) }
					.double_ { core.double_value(f64(cursor)) }
					else { core.int_value_i64(cursor) }
				}
			}
			.iterate {
				if cursor > 0 {
					seed_val = call_apply(mut vm, sd.lam, seed_val, mut ts)!
				}
				e = seed_val
			}
			.generate {
				e = call_get(mut vm, sd.lam, mut ts)!
			}
			.empty { return false }
		}
		mut opt := ?core.JavaValue(e)
		stopped := stream_chain(mut vm, stages, mut cur, mut seen, mut scount, mut ttaken, mut opt, mut ts)!
		if stopped {
			return true
		}
		cursor++
	}
	return false
}

pub fn run_stream_elements(mut vm core.Vm, sd &core.StreamData, mut ts &core.ThreadState, max i64) ![]core.JavaValue {
	// locate the first sorted stage: it forces a materialization boundary
	mut sort_idx := -1
	for i, stg in sd.stages {
		if stg.kind in [.sorted, .sorted_cmp] {
			sort_idx = i
			break
		}
	}
	mut scount := []i64{len: sd.stages.len}
	mut ttaken := []bool{len: sd.stages.len}
	for i, stg in sd.stages {
		scount[i] = stg.a
	}
	mut seen := []string{}
	mut cur := []core.JavaValue{}
	if sort_idx == -1 {
		stream_pull(mut vm, sd.stages, sd, mut cur, mut seen, mut scount, mut ttaken, max, mut ts)!
		return cur
	}
	// pull everything through the pre-sorted segment, sort, then run the
	// remaining stages over the sorted list (full materialization — Java does
	// the same: sorted forces evaluation of the whole source)
	stream_pull(mut vm, sd.stages[..sort_idx], sd, mut cur, mut seen, mut scount, mut ttaken, -1, mut ts)!
	cmp := sd.stages[sort_idx].lam
	stream_sorted(mut vm, mut cur, cmp, mut ts)!
	mut sd2 := core.StreamData{
		kind:   sd.kind
		src:    .list
		list:   cur.clone()
		seed:   sd.seed
		lam:    sd.lam
		lo:     0
		hi:     0
		stages: sd.stages[sort_idx + 1..].clone()
	}
	return run_stream_elements(mut vm, sd2, mut ts, max)
}

// --------------------------------------------------------------------------
// Terminals
// --------------------------------------------------------------------------

fn stream_elem_kind(sd &core.StreamData) core.ValueKind {
	return match sd.kind {
		.int_ { core.ValueKind.int }
		.long_ { core.ValueKind.long }
		.double_ { core.ValueKind.double }
		else { core.ValueKind.reference }
	}
}

fn stream_array_desc(sd &core.StreamData) string {
	return match sd.kind {
		.int_ { '[I' }
		.long_ { '[J' }
		.double_ { '[D' }
		else { '[Ljava/lang/Object;' }
	}
}

fn stream_make_optional(mut vm core.Vm, sd &core.StreamData, v core.JavaValue) !core.JavaValue {
	cls := match sd.kind {
		.int_ { 'java/util/OptionalInt' }
		.long_ { 'java/util/OptionalLong' }
		.double_ { 'java/util/OptionalDouble' }
		else { 'java/util/Optional' }
	}
	val_desc := match sd.kind {
		.int_ { 'I' }
		.long_ { 'J' }
		.double_ { 'D' }
		else { 'Ljava/lang/Object;' }
	}
	rc := vm.resolve_class(cls)!
	ref := vm.alloc_instance(cls, int(rc.layout.len))!
	vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
	vm.set_inst_slot(rc, ref, 'value:${val_desc}', v)!
	return core.reference_value(ref)
}

fn stream_make_empty_optional(mut vm core.Vm, sk core.StreamKind) !core.JavaValue {
	cls := match sk {
		.int_ { 'java/util/OptionalInt' }
		.long_ { 'java/util/OptionalLong' }
		.double_ { 'java/util/OptionalDouble' }
		else { 'java/util/Optional' }
	}
	rc := vm.resolve_class(cls)!
	ref := vm.alloc_instance(cls, int(rc.layout.len))!
	vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
	return core.reference_value(ref)
}

fn register_stream_terminals(mut vm core.Vm, cls string, sk core.StreamKind) {
	vm.register_native(cls, 'forEach', if sk == core.StreamKind.int_ {
		'(Ljava/util/function/IntConsumer;)V'
	} else if sk == core.StreamKind.long_ {
		'(Ljava/util/function/LongConsumer;)V'
	} else if sk == core.StreamKind.double_ {
		'(Ljava/util/function/DoubleConsumer;)V'
	} else {
		'(Ljava/util/function/Consumer;)V'
	},
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			for e in elems {
				call_accept(mut vm, args[0].ref, e, mut ts)!
			}
			return core.void_value()
		})
	term := if sk == core.StreamKind.ref {
		'(Ljava/util/function/Predicate;)Z'
	} else {
		'(' + if sk == core.StreamKind.int_ {
			'Ljava/util/function/IntPredicate;'
		} else if sk == core.StreamKind.long_ {
			'Ljava/util/function/LongPredicate;'
		} else {
			'Ljava/util/function/DoublePredicate;'
		} + ')Z'
	}
	register_match_terminals(mut vm, cls, term, sk)
	vm.register_native(cls, 'findFirst', '()' + optional_ret(sk),
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, 1)!
			if elems.len == 0 {
				return stream_make_empty_optional(mut vm, sk)!
			}
			return stream_make_optional(mut vm, sd, elems[0])!
		})
	vm.register_native(cls, 'findAny', '()' + optional_ret(sk),
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, 1)!
			if elems.len == 0 {
				return stream_make_empty_optional(mut vm, sk)!
			}
			return stream_make_optional(mut vm, sd, elems[0])!
		})
	vm.register_native(cls, 'toArray', '()' + stream_array_desc_for(sk),
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			ek := stream_elem_kind(sd)
			arr := vm.alloc_array(ek, stream_array_desc(sd), elems.len)!
			mut ao := vm.heap(arr)!
			for i, e in elems {
				ao.arr[i] = e
			}
			return core.reference_value(arr)
		})
	vm.register_native(cls, 'collect', '(Ljava/util/stream/Collector;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_collect(mut vm, core.reference_value(ctx.receiver), args[0], mut ctx.thread)!
		})
	vm.register_native(cls, 'reduce', '(' + stream_self_desc(sk) + 'Ljava/util/function/BinaryOperator;)Ljava/lang/Object;',
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			mut acc := args[1]
			for e in elems {
				o := vm.heap(args[2].ref)!
				acc = vm.invoke_virtual_dispatch(args[2].ref, o.class_name, none, 'apply', reduce_apply_desc(sk), [
					acc,
					e,
				], mut ts)!
			}
			return acc
		})
	if sk == core.StreamKind.ref {
		vm.register_native(cls, 'reduce', '(Ljava/util/function/BinaryOperator;)Ljava/util/Optional;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
				mut ts := ctx.thread
				elems := run_stream_elements(mut vm, sd, mut ts, -1)!
				if elems.len == 0 {
					return core.null_value()
				}
				mut acc := elems[0]
				for i := 1; i < elems.len; i++ {
					o := vm.heap(args[1].ref)!
					acc = vm.invoke_virtual_dispatch(args[1].ref, o.class_name, none, 'apply', '(Ljava/lang/Object;)Ljava/lang/Object;', [
						acc,
						elems[i],
					], mut ts)!
				}
				rc := vm.resolve_class('java/util/Optional')!
				ref := vm.alloc_instance('java/util/Optional', int(rc.layout.len))!
				vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
				vm.set_inst_slot(rc, ref, 'value:Ljava/lang/Object;', acc)!
				return core.reference_value(ref)
			})
		vm.register_native(cls, 'min', '(Ljava/util/Comparator;)Ljava/util/Optional;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_min_max(mut vm, core.reference_value(ctx.receiver), args[0], mut ctx.thread, true)!
			})
		vm.register_native(cls, 'max', '(Ljava/util/Comparator;)Ljava/util/Optional;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return stream_min_max(mut vm, core.reference_value(ctx.receiver), args[0], mut ctx.thread, false)!
			})
		vm.register_native(cls, 'count', '()J',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
				mut ts := ctx.thread
				elems := run_stream_elements(mut vm, sd, mut ts, -1)!
				return core.long_value(elems.len)
			})
	}
}

fn reduce_apply_desc(sk core.StreamKind) string {
	return match sk {
		.int_ { '(II)I' }
		.long_ { '(JJ)J' }
		.double_ { '(DD)D' }
		else { '(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;' }
	}
}

fn stream_self_desc(sk core.StreamKind) string {
	return match sk {
		.int_ { 'II' }
		.long_ { 'JJ' }
		.double_ { 'DD' }
		else { 'Ljava/lang/Object;' }
	}
}

fn optional_ret(sk core.StreamKind) string {
	return match sk {
		.int_ { 'Ljava/util/OptionalInt;' }
		.long_ { 'Ljava/util/OptionalLong;' }
		.double_ { 'Ljava/util/OptionalDouble;' }
		else { 'Ljava/util/Optional;' }
	}
}

fn stream_array_desc_for(sk core.StreamKind) string {
	return match sk {
		.int_ { '[I' }
		.long_ { '[J' }
		.double_ { '[D' }
		else { '[Ljava/lang/Object;' }
	}
}

fn register_match_terminals(mut vm core.Vm, cls string, desc string, sk core.StreamKind) {
	for nm in ['anyMatch', 'allMatch', 'noneMatch'] {
		name := nm
		vm.register_native(cls, name, desc,
			fn [name] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
				mut ts := ctx.thread
				elems := run_stream_elements(mut vm, sd, mut ts, -1)!
				mut hit := false
				for e in elems {
					hit = call_test(mut vm, args[0].ref, e, mut ts)!
					if name == 'anyMatch' && hit {
						break
					}
					if name == 'allMatch' && !hit {
						break
					}
				}
				if name == 'anyMatch' {
					return core.bool_value(hit)
				}
				if name == 'allMatch' {
					return core.bool_value(elems.len > 0 && hit)
				}
				return core.bool_value(!hit)
			})
	}
}

fn stream_min_max(mut vm core.Vm, sv core.JavaValue, cmp core.JavaValue, mut ts &core.ThreadState, is_min bool) !core.JavaValue {
	sd := stream_state(mut vm, sv)!
	elems := run_stream_elements(mut vm, sd, mut ts, -1)!
	if elems.len == 0 {
		return core.null_value()
	}
	mut best := elems[0]
	for i := 1; i < elems.len; i++ {
		c := call_compare(mut vm, cmp.ref, elems[i], best, mut ts)!
		if (is_min && c < 0) || (!is_min && c > 0) {
			best = elems[i]
		}
	}
	rc := vm.resolve_class('java/util/Optional')!
	ref := vm.alloc_instance('java/util/Optional', int(rc.layout.len))!
	vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
	vm.set_inst_slot(rc, ref, 'value:Ljava/lang/Object;', best)!
	return core.reference_value(ref)
}

// register_int_terminals: numeric terminals for IntStream/LongStream.
fn register_int_terminals(mut vm core.Vm, cls string, sk core.StreamKind) {
	vm.register_native(cls, 'sum', if sk == core.StreamKind.int_ { '()I' } else { '()J' },
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			mut sum := i64(0)
			for e in elems {
				sum += e.i
			}
			if sk == core.StreamKind.int_ {
				return core.int_value_i64(sum)
			}
			return core.long_value(sum)
		})
	vm.register_native(cls, 'average', '()Ljava/util/OptionalDouble;',
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			rc := vm.resolve_class('java/util/OptionalDouble')!
			ref := vm.alloc_instance('java/util/OptionalDouble', int(rc.layout.len))!
			if elems.len == 0 {
				vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
				return core.reference_value(ref)
			}
			mut sum := f64(0)
			for e in elems {
				if sk == core.StreamKind.double_ {
					sum += e.f
				} else {
					sum += f64(e.i)
				}
			}
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
			vm.set_inst_slot(rc, ref, 'value:D', core.double_value(sum / f64(elems.len)))!
			return core.reference_value(ref)
		})
	vm.register_native(cls, 'count', '()J',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			return core.long_value(elems.len)
		})
	vm.register_native(cls, 'summarystatistics', '()Ljava/util/IntSummaryStatistics;',
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			cls_name := if sk == core.StreamKind.long_ {
				'java/util/LongSummaryStatistics'
			} else {
				'java/util/IntSummaryStatistics'
			}
			src := vm.resolve_class(cls_name)!
			ref := vm.alloc_instance(cls_name, int(src.layout.len))!
			mut count := i64(0)
			mut sum := i64(0)
			mut mn := i64(9223372036854775807)
			mut mx := i64(-9223372036854775808)
			for e in elems {
				count++
				sum += e.i
				if e.i < mn {
					mn = e.i
				}
				if e.i > mx {
					mx = e.i
				}
			}
			vm.set_inst_slot(src, ref, 'count:J', core.long_value(count))!
			vm.set_inst_slot(src, ref, 'sum:J', core.long_value(sum))!
			vm.set_inst_slot(src, ref, 'min:I', core.int_value_i64(mn))!
			vm.set_inst_slot(src, ref, 'max:I', core.int_value_i64(mx))!
			return core.reference_value(ref)
		})
	vm.register_native(cls, 'toArray', '()' + stream_array_desc_for(sk),
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			ek := stream_elem_kind(sd)
			arr := vm.alloc_array(ek, stream_array_desc(sd), elems.len)!
			mut ao := vm.heap(arr)!
			for i, e in elems {
				ao.arr[i] = e
			}
			return core.reference_value(arr)
		})
	vm.register_native(cls, 'summaryStatistics', '()Ljava/util/IntSummaryStatistics;',
		fn [sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			cls_name := if sk == core.StreamKind.long_ {
				'java/util/LongSummaryStatistics'
			} else {
				'java/util/IntSummaryStatistics'
			}
			src := vm.resolve_class(cls_name)!
			ref := vm.alloc_instance(cls_name, int(src.layout.len))!
			mut count := i64(0)
			mut sum := i64(0)
			mut mn := i64(9223372036854775807)
			mut mx := i64(-9223372036854775808)
			for e in elems {
				count++
				sum += e.i
				if e.i < mn {
					mn = e.i
				}
				if e.i > mx {
					mx = e.i
				}
			}
			vm.set_inst_slot(src, ref, 'count:J', core.long_value(count))!
			vm.set_inst_slot(src, ref, 'sum:J', core.long_value(sum))!
			vm.set_inst_slot(src, ref, 'min:I', core.int_value_i64(mn))!
			vm.set_inst_slot(src, ref, 'max:I', core.int_value_i64(mx))!
			return core.reference_value(ref)
		})
	vm.register_native(cls, 'collect', '(Ljava/util/stream/Collector;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return stream_collect(mut vm, core.reference_value(ctx.receiver), args[0], mut ctx.thread)!
		})
	register_min_max_prim(mut vm, cls, sk)
	// IntStream.mapToLong / asDoubleStream deferred; map for LongStream via
	// LongUnaryOperator handled in register_stream_intermediate.
}

fn register_min_max_prim(mut vm core.Vm, cls string, sk core.StreamKind) {
	for nm in ['min', 'max'] {
		name := nm
		vm.register_native(cls, name, '()' + optional_ret(sk),
			fn [name, sk] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
				mut ts := ctx.thread
				elems := run_stream_elements(mut vm, sd, mut ts, -1)!
				if elems.len == 0 {
					return stream_make_empty_optional(mut vm, sk)!
				}
				mut best := elems[0]
				for i := 1; i < elems.len; i++ {
					if name == 'min' && elems[i].i < best.i {
						best = elems[i]
					}
					if name == 'max' && elems[i].i > best.i {
						best = elems[i]
					}
				}
				return stream_make_optional(mut vm, sd, best)!
			})
	}
}

fn register_double_terminals(mut vm core.Vm) {
	cls := 'java/util/stream/DoubleStream'
	vm.register_native(cls, 'sum', '()D',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			mut sum := f64(0)
			for e in elems {
				sum += e.f
			}
			return core.double_value(sum)
		})
	vm.register_native(cls, 'count', '()J',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			sd := stream_state(mut vm, core.reference_value(ctx.receiver))!
			mut ts := ctx.thread
			elems := run_stream_elements(mut vm, sd, mut ts, -1)!
			return core.long_value(elems.len)
		})
	register_min_max_prim(mut vm, cls, core.StreamKind.double_)
}

// --------------------------------------------------------------------------
// Optional family
// --------------------------------------------------------------------------

fn register_optional_natives(mut vm core.Vm) {
	o := 'java/util/Optional'
	vm.register_native(o, 'empty', '()Ljava/util/Optional;',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			ref := vm.alloc_instance(o, int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
			return core.reference_value(ref)
		})
	vm.register_native(o, 'of', '(Ljava/lang/Object;)Ljava/util/Optional;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'Optional.of(null)')
			}
			return optional_of_nullable(mut vm, args[0])!
		})
	vm.register_native(o, 'ofNullable', '(Ljava/lang/Object;)Ljava/util/Optional;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return optional_of_nullable(mut vm, args[0])!
		})
	vm.register_native(o, 'isPresent', '()Z',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			v := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return core.bool_value(false) }
			return core.bool_value(v.i != 0)
		})
	vm.register_native(o, 'isEmpty', '()Z',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			v := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return core.bool_value(true) }
			return core.bool_value(v.i == 0)
		})
	vm.register_native(o, 'get', '()Ljava/lang/Object;',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return core.null_value() }
			if p.i == 0 {
				return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'No value present')
			}
			return vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
		})
	vm.register_native(o, 'orElse', '(Ljava/lang/Object;)Ljava/lang/Object;',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return args[0] }
			if p.i == 0 {
				return args[0]
			}
			v := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { args[0] }
			return v
		})
	vm.register_native(o, 'orElseGet', '(Ljava/util/function/Supplier;)Ljava/lang/Object;',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return args[0] }
			if p.i == 0 {
				mut ts := ctx.thread
				return call_get(mut vm, args[1].ref, mut ts)!
			}
			v := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { args[0] }
			return v
		})
	vm.register_native(o, 'ifPresent', '(Ljava/util/function/Consumer;)V',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { core.bool_value(false) }
			if p.i != 0 {
				v := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
				mut ts := ctx.thread
				call_accept(mut vm, args[1].ref, v, mut ts)!
			}
			return core.void_value()
		})
	vm.register_native(o, 'filter', '(Ljava/util/function/Predicate;)Ljava/util/Optional;',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { core.bool_value(false) }
			if p.i == 0 {
				return core.reference_value(ctx.receiver)
			}
			mut ts := ctx.thread
			v := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
			keep := call_test(mut vm, args[1].ref, v, mut ts)!
			if !keep {
				return optional_of_nullable(mut vm, core.null_value())!
			}
			return core.reference_value(ctx.receiver)
		})
	vm.register_native(o, 'map', '(Ljava/util/function/Function;)Ljava/util/Optional;',
		fn [o] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(o)!
			pv := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { core.bool_value(false) }
			if pv.i == 0 {
				return optional_of_nullable(mut vm, core.null_value())!
			}
			mut ts := ctx.thread
			v := vm.inst_slot(rc, ctx.receiver, 'value:Ljava/lang/Object;') or { core.null_value() }
			nv := call_apply(mut vm, args[1].ref, v, mut ts)!
			return optional_of_nullable(mut vm, nv)!
		})
	// primitive optionals: get + orElse + isPresent
	for po in [['java/util/OptionalInt', 'getAsInt', 'value:I', 'I'],
		['java/util/OptionalLong', 'getAsLong', 'value:J', 'J'],
		['java/util/OptionalDouble', 'getAsDouble', 'value:D', 'D']] {
		po_cls := po[0]
		getter := po[1]
		vslot := po[2]
		vdesc := po[3]
		desc := '()' + vdesc
		vm.register_native(po_cls, getter, desc,
			fn [po_cls, vslot] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				pc := vm.resolve_class(po_cls)!
				p := vm.inst_slot(pc, ctx.receiver, 'present:Z') or { return core.int_value(0) }
				if p.i == 0 {
					return vm.throw_java(mut ctx.thread, 'java/util/NoSuchElementException', 'No value present')
				}
				return vm.inst_slot(pc, ctx.receiver, vslot) or { core.null_value() }
			})
		_ = vdesc
		vm.register_native(po_cls, 'isPresent', '()Z',
			fn [po_cls] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				pc := vm.resolve_class(po_cls)!
				p := vm.inst_slot(pc, ctx.receiver, 'present:Z') or { return core.bool_value(false) }
				return core.bool_value(p.i != 0)
			})
		vm.register_native(po_cls, 'isEmpty', '()Z',
			fn [po_cls] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				pc := vm.resolve_class(po_cls)!
				p := vm.inst_slot(pc, ctx.receiver, 'present:Z') or { return core.bool_value(true) }
				return core.bool_value(p.i == 0)
			})
	}
	vm.register_native('java/util/OptionalInt', 'of', '(I)Ljava/util/OptionalInt;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalInt')!
			ref := vm.alloc_instance('java/util/OptionalInt', int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
			vm.set_inst_slot(rc, ref, 'value:I', args[0])!
			return core.reference_value(ref)
		})
	vm.register_native('java/util/OptionalInt', 'empty', '()Ljava/util/OptionalInt;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalInt')!
			ref := vm.alloc_instance('java/util/OptionalInt', int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
			return core.reference_value(ref)
		})
	vm.register_native('java/util/OptionalInt', 'orElse', '(I)I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalInt')!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return args[0] }
			if p.i == 0 {
				return args[0]
			}
			return vm.inst_slot(rc, ctx.receiver, 'value:I') or { args[0] }
		})
	vm.register_native('java/util/LongStream', 'of', '(J)Ljava/util/stream/LongStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut d := core.StreamData{ kind: .long_, src: .list, list: [args[0]]! }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native('java/util/OptionalLong', 'of', '(J)Ljava/util/OptionalLong;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalLong')!
			ref := vm.alloc_instance('java/util/OptionalLong', int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
			vm.set_inst_slot(rc, ref, 'value:J', args[0])!
			return core.reference_value(ref)
		})
	vm.register_native('java/util/OptionalLong', 'empty', '()Ljava/util/OptionalLong;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalLong')!
			ref := vm.alloc_instance('java/util/OptionalLong', int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
			return core.reference_value(ref)
		})
	vm.register_native('java/util/OptionalLong', 'orElse', '(J)J',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalLong')!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return args[0] }
			if p.i == 0 {
				return args[0]
			}
			return vm.inst_slot(rc, ctx.receiver, 'value:J') or { args[0] }
		})
	vm.register_native('java/util/OptionalDouble', 'of', '(D)Ljava/util/OptionalDouble;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalDouble')!
			ref := vm.alloc_instance('java/util/OptionalDouble', int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
			vm.set_inst_slot(rc, ref, 'value:D', args[0])!
			return core.reference_value(ref)
		})
	vm.register_native('java/util/OptionalDouble', 'empty', '()Ljava/util/OptionalDouble;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalDouble')!
			ref := vm.alloc_instance('java/util/OptionalDouble', int(rc.layout.len))!
			vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
			return core.reference_value(ref)
		})
	vm.register_native('java/util/OptionalDouble', 'orElse', '(D)D',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/util/OptionalDouble')!
			p := vm.inst_slot(rc, ctx.receiver, 'present:Z') or { return args[0] }
			if p.i == 0 {
				return args[0]
			}
			return vm.inst_slot(rc, ctx.receiver, 'value:D') or { args[0] }
		})
}

fn optional_of_nullable(mut vm core.Vm, v core.JavaValue) !core.JavaValue {
	rc := vm.resolve_class('java/util/Optional')!
	ref := vm.alloc_instance('java/util/Optional', int(rc.layout.len))!
	if core.is_null(v) {
		vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(false))!
	} else {
		vm.set_inst_slot(rc, ref, 'present:Z', core.bool_value(true))!
		vm.set_inst_slot(rc, ref, 'value:Ljava/lang/Object;', v)!
	}
	return core.reference_value(ref)
}

// --------------------------------------------------------------------------
// Collectors (marker-based: CollectorImpl.kind selects the reduction;
// extra slots carry the user lambdas for toMap/groupingBy/mapping)
// --------------------------------------------------------------------------

// marker kinds
const coll_to_list = 1
const coll_to_set = 2
const coll_to_map = 3
const coll_to_map_merge = 4
const coll_joining = 5
const coll_counting = 6
const coll_summing_int = 7
const coll_summing_long = 8
const coll_summing_dbl = 9
const coll_averaging = 10
const coll_grouping = 11
const coll_partition = 12
const coll_mapping = 13

fn coll_impl(mut vm core.Vm, kind int, a core.JavaValue, b core.JavaValue, c core.JavaValue) !core.JavaValue {
	ref := vm.alloc_instance('java/util/stream/CollectorImpl', 4)!
	mut o := vm.heap(ref)!
	o.slots[0] = core.int_value(kind)
	o.slots[1] = a
	o.slots[2] = b
	o.slots[3] = c
	return core.reference_value(ref)
}

fn register_collector_natives(mut vm core.Vm) {
	c := 'java/util/stream/Collectors'
	vm.register_native(c, 'toList', '()Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_to_list, core.null_value(), core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'toSet', '()Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_to_set, core.null_value(), core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'toMap', '(Ljava/util/function/Function;Ljava/util/function/Function;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_to_map, args[0], args[1], core.null_value())!
		})
	vm.register_native(c, 'toMap', '(Ljava/util/function/Function;Ljava/util/function/Function;Ljava/util/function/BinaryOperator;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_to_map_merge, args[0], args[1], args[2])!
		})
	vm.register_native(c, 'joining', '()Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			empty := core.reference_value(vm.alloc_string_uninterned(core.string_to_units(''))!)
			return coll_impl(mut vm, coll_joining, empty, empty, empty)!
		})
	vm.register_native(c, 'joining', '(Ljava/lang/CharSequence;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_joining, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'joining', '(Ljava/lang/CharSequence;Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_joining, args[0], args[1], args[2])!
		})
	vm.register_native(c, 'counting', '()Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_counting, core.null_value(), core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'summingInt', '(Ljava/util/function/ToIntFunction;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_summing_int, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'summingLong', '(Ljava/util/function/ToLongFunction;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_summing_long, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'summingDouble', '(Ljava/util/function/ToDoubleFunction;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_summing_dbl, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'averagingInt', '(Ljava/util/function/ToIntFunction;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_averaging, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'averagingLong', '(Ljava/util/function/ToLongFunction;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_averaging, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'averagingDouble', '(Ljava/util/function/ToDoubleFunction;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_averaging, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'groupingBy', '(Ljava/util/function/Function;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_grouping, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'groupingBy', '(Ljava/util/function/Function;Ljava/util/stream/Collector;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_grouping, args[0], args[1], core.null_value())!
		})
	vm.register_native(c, 'partitioningBy', '(Ljava/util/function/Predicate;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_partition, args[0], core.null_value(), core.null_value())!
		})
	vm.register_native(c, 'mapping', '(Ljava/util/function/Function;Ljava/util/stream/Collector;)Ljava/util/stream/Collector;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return coll_impl(mut vm, coll_mapping, args[0], args[1], core.null_value())!
		})
}

// coll_elem applies the collector's value-extraction lambda (toMap value /
// summing / averaging / mapping) — null lam means the element itself.
fn coll_elem(mut vm core.Vm, lam core.JavaValue, e core.JavaValue, sam string, mut ts &core.ThreadState) !core.JavaValue {
	if core.is_null(lam) {
		return e
	}
	o := vm.heap(lam.ref)!
	return vm.invoke_virtual_dispatch(lam.ref, o.class_name, none, sam, '(Ljava/lang/Object;)' + sam_ret(sam), [e], mut ts)!
}

// box_if_raw wraps a raw primitive JavaValue into its wrapper object —
// Function.apply bridging returns boxed values in real Java.
fn box_if_raw(mut vm core.Vm, v core.JavaValue) !core.JavaValue {
	if v.kind == .reference {
		return v
	}
	wrapper := match v.kind {
		.int, .short, .byte, .boolean { 'java/lang/Integer' }
		.long { 'java/lang/Long' }
		.double { 'java/lang/Double' }
		.float { 'java/lang/Float' }
		.char { 'java/lang/Character' }
		else { return v }
	}
	return alloc_box(mut vm, wrapper, v)!
}

fn sam_ret(sam string) string {
	return match sam {
		'applyAsLong' { 'J' }
		'applyAsDouble' { 'D' }
		else { 'I' }
	}
}

// stream_collect drives the CollectorImpl reduction.
fn stream_collect(mut vm core.Vm, sv core.JavaValue, coll core.JavaValue, mut ts &core.ThreadState) !core.JavaValue {
	sd := stream_state(mut vm, sv)!
	elems := run_stream_elements(mut vm, sd, mut ts, -1)!
	co := vm.heap(coll.ref)!
	kind := co.slots[0].i
	a := co.slots[1]
	b := co.slots[2]
	cc := co.slots[3]
	return stream_collect_kind(mut vm, kind, elems, a, b, cc, mut ts)!
}

fn stream_collect_kind(mut vm core.Vm, kind i64, elems []core.JavaValue, a core.JavaValue, b core.JavaValue, cc core.JavaValue, mut ts &core.ThreadState) !core.JavaValue {
	match kind {
		coll_to_list {
			ref := vm.alloc_instance('java/util/ArrayList', 0)!
			mut o := vm.heap(ref)!
			o.jlist = elems
			return core.reference_value(ref)
		}
		coll_to_set {
			ref := vm.alloc_instance('java/util/HashSet', 0)!
			mut o := vm.heap(ref)!
			o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
			mut jm := vm.jmap_of(ref)!
			for e in elems {
				_ = vm.jmap_put(mut ts, mut jm, e, e) or { continue }
			}
			return core.reference_value(ref)
		}
		coll_to_map, coll_to_map_merge {
			ref := vm.alloc_instance('java/util/HashMap', 0)!
			mut o := vm.heap(ref)!
			o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
			mut jm := vm.jmap_of(ref)!
			for e in elems {
				kraw := call_apply(mut vm, a.ref, e, mut ts)!
				k := box_if_raw(mut vm, kraw)!
				vraw := call_apply(mut vm, b.ref, e, mut ts)!
				v := box_if_raw(mut vm, vraw)!
				vm.jmap_put(mut ts, mut jm, k, v)!
			}
			return core.reference_value(ref)
		}
		coll_joining {
			// slots: a=delimiter, b=prefix, c=suffix
			delim := if core.is_null(a) { '' } else { vm.string_of_ref(a.ref)! }
			prefix := if core.is_null(b) { '' } else { vm.string_of_ref(b.ref)! }
			suffix := if core.is_null(cc) { '' } else { vm.string_of_ref(cc.ref)! }
			mut out := core.string_to_units(prefix)
			for i, e in elems {
				if i > 0 {
					out << core.string_to_units(delim)
				}
				s := vm.java_tostring_value(e.ref, mut ts)!
				out << core.string_to_units(s)
			}
			out << core.string_to_units(suffix)
			return core.reference_value(vm.alloc_string_uninterned(out)!)
		}
		coll_counting {
			return core.long_value(elems.len)
		}
		coll_summing_int {
			mut sum := i64(0)
			for e in elems {
				v := coll_elem(mut vm, a, e, 'applyAsInt', mut ts)!
				sum += v.i
			}
			return alloc_box(mut vm, 'java/lang/Integer', core.int_value_i64(sum))!
		}
		coll_summing_long {
			mut sum := i64(0)
			for e in elems {
				v := coll_elem(mut vm, a, e, 'applyAsLong', mut ts)!
				sum += v.i
			}
			return alloc_box(mut vm, 'java/lang/Long', core.long_value(sum))!
		}
		coll_summing_dbl {
			mut sum := f64(0)
			for e in elems {
				v := coll_elem(mut vm, a, e, 'applyAsDouble', mut ts)!
				if v.kind == .reference {
					ub := vm.unbox(v.ref)!
					sum += if ub.kind == .double { ub.f } else { f64(ub.i) }
				} else if v.kind == .double {
					sum += v.f
				} else {
					sum += f64(v.i)
				}
			}
			return alloc_box(mut vm, 'java/lang/Double', core.double_value(sum))!
		}
		coll_averaging {
			mut sum := f64(0)
			for e in elems {
				v := coll_elem(mut vm, a, e, 'applyAsDouble', mut ts)!
				if v.kind == .reference {
					ub := vm.unbox(v.ref)!
					if ub.kind == .double {
						sum += ub.f
					} else {
						sum += f64(ub.i)
					}
				} else if v.kind == .double {
					sum += v.f
				} else {
					sum += f64(v.i)
				}
			}
			if elems.len == 0 {
				return alloc_box(mut vm, 'java/lang/Double', core.double_value(0.0))!
			}
			return alloc_box(mut vm, 'java/lang/Double', core.double_value(sum / f64(elems.len)))!
		}
		coll_grouping {
			ref := vm.alloc_instance('java/util/HashMap', 0)!
			mut o := vm.heap(ref)!
			o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
			mut jm := vm.jmap_of(ref)!
			// group into ArrayList buckets
			for e in elems {
				k := call_apply(mut vm, a.ref, e, mut ts)!
				res := vm.jmap_get_entry(mut ts, jm, k) or { core.MapEntryOpt{} }
				mut lref := core.ObjectRef{ id: 0 }
				if res.found {
					lref = res.entry.val
				}
				if lref.id == 0 {
					lref = vm.alloc_instance('java/util/ArrayList', 0)!
					mut lo := vm.heap(lref)!
					lo.jlist = []core.JavaValue{}
					vm.jmap_put(mut ts, mut jm, k, core.reference_value(lref))!
				}
				vm.jlist_append(lref, e)!
			}
			return core.reference_value(ref)
		}
		coll_partition {
			ref := vm.alloc_instance('java/util/HashMap', 0)!
			mut o := vm.heap(ref)!
			o.jmap = &core.JavaMap{ buckets: map[i64][]core.MapEntry{} }
			mut jm := vm.jmap_of(ref)!
			tlist := vm.alloc_instance('java/util/ArrayList', 0)!
			vm.heap(tlist)!.jlist = []core.JavaValue{}
			flist := vm.alloc_instance('java/util/ArrayList', 0)!
			vm.heap(flist)!.jlist = []core.JavaValue{}
			tbool := core.bool_value(true)
			fbool := core.bool_value(false)
			vm.jmap_put(mut ts, mut jm, tbool, core.reference_value(tlist))!
			vm.jmap_put(mut ts, mut jm, fbool, core.reference_value(flist))!
			for e in elems {
				keep := call_test(mut vm, a.ref, e, mut ts)!
				if keep {
					vm.jlist_append(tlist, e)!
				} else {
					vm.jlist_append(flist, e)!
				}
			}
			return core.reference_value(ref)
		}
		coll_mapping {
			// apply mapping fn per element, then feed the downstream collector
			mut mapped := []core.JavaValue{}
			for e in elems {
				v := call_apply(mut vm, a.ref, e, mut ts)!
				mapped << v
			}
			mut d2 := core.StreamData{ kind: .ref, src: .list, list: mapped }
			wrapped := stream_alloc(mut vm, d2)!
			return stream_collect(mut vm, wrapped, b, mut ts)!
		}
		else {
			return core.null_value()
		}
	}
}

// stream() on the collections: ArrayList (jlist) and HashSet (jmap keys).
fn register_collection_streams(mut vm core.Vm) {
	vm.register_native('java/util/ArrayList', 'stream', '()Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			items := vm.jlist_of(ctx.receiver)!
			mut d := core.StreamData{ kind: .ref, src: .list, list: items.clone() }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native('java/util/HashSet', 'stream', '()Ljava/util/stream/Stream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			jm := vm.jmap_of(ctx.receiver)!
			mut items := []core.JavaValue{}
			for _, bucket in jm.buckets {
				for e in bucket {
					items << core.reference_value(e.key)
				}
			}
			mut d := core.StreamData{ kind: .ref, src: .list, list: items }
			return stream_alloc(mut vm, d)!
		})
}

// IntSummaryStatistics/LongSummaryStatistics shapes with numeric getters.
fn register_summary_shapes(mut vm core.Vm) {
	for s in [
		['java/util/IntSummaryStatistics', 'count:J', 'sum:J', 'min:I', 'max:I'],
		['java/util/LongSummaryStatistics', 'count:J', 'sum:J', 'min:J', 'max:J'],
	] {
		cls := s[0]
		count_slot := s[1]
		sum_slot := s[2]
		min_slot := s[3]
		max_slot := s[4]
		vm.register_jdk_class(
			name:    cls
			super_c: 'java/lang/Object'
			fields:  [
				core.jdk_field('count', 'J'),
				core.jdk_field('sum', 'J'),
				core.jdk_field('min', if cls.contains('Long') { 'J' } else { 'I' }),
				core.jdk_field('max', if cls.contains('Long') { 'J' } else { 'I' }),
			]
		)
		vm.register_native(cls, 'getCount', '()J',
			fn [count_slot] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				sc := vm.resolve_class(count_slot.all_before(':'))!
				return vm.inst_slot(sc, ctx.receiver, count_slot) or { core.long_value(0) }
			})
		vm.register_native(cls, 'getSum', '()J',
			fn [sum_slot] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				sc := vm.resolve_class(sum_slot.all_before(':'))!
				return vm.inst_slot(sc, ctx.receiver, sum_slot) or { core.long_value(0) }
			})
		vm.register_native(cls, 'getMin', if cls.contains('Long') { '()J' } else { '()I' },
			fn [min_slot, cls] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				sc := vm.resolve_class(min_slot.all_before(':'))!
				v := vm.inst_slot(sc, ctx.receiver, min_slot) or { core.int_value(0) }
				if cls.contains('Long') {
					return core.long_value(v.i)
				}
				return v
			})
		vm.register_native(cls, 'getMax', if cls.contains('Long') { '()J' } else { '()I' },
			fn [max_slot, cls] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				sc := vm.resolve_class(max_slot.all_before(':'))!
				v := vm.inst_slot(sc, ctx.receiver, max_slot) or { core.int_value(0) }
				if cls.contains('Long') {
					return core.long_value(v.i)
				}
				return v
			})
		_ = sum_slot
		_ = min_slot
		_ = max_slot
		_ = count_slot
	}
}
