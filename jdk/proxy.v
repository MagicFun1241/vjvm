module jdk

import vjvm.core

// java.lang.reflect.Proxy: one synthetic class per (interface set, VM) whose
// methods are native stubs that box arguments and dispatch to the proxy's
// InvocationHandler. The proxy instance carries no fields — the handler
// lives in the proxy_handlers side table keyed by object id, so every stub
// can re-derive it from ctx.receiver.

// proxy_method is one proxied method plus the interface that declared it
// (the Method mirror handed to the handler reports that declarer).
@[heap]
struct ProxyMethod {
pub:
	mi   core.MethodInfo
	decl &core.RuntimeClass
}

// proxy_handler_for returns the InvocationHandler of a proxy instance.
fn proxy_handler_for(mut vm core.Vm, r core.ObjectRef) !core.ObjectRef {
	vm.inner.juc_sync.lock()
	defer {
		vm.inner.juc_sync.unlock()
	}
	return vm.inner.proxy_handlers[r.id] or {
		return core.VmError{ kind: .runtime, message: 'not a proxy instance', offset: -1 }
	}
}

// proxy_collect_iface_methods gathers the public instance methods of each
// interface (and its super-interfaces), deduped by name:descriptor, first
// declarer first.
fn proxy_collect_iface_methods(mut vm core.Vm, iface_names []string) ![]ProxyMethod {
	mut seen := map[string]bool
	mut out := []ProxyMethod{}
	for iname in iface_names {
		rc := vm.resolve_class(iname)!
		mut queue := [rc]
		for queue.len > 0 {
			cur := queue[0]
			queue = queue[1..]
			for _, m in cur.methods_by_key {
				if m.access & core.acc_static != 0 || m.access & core.acc_private != 0 {
					continue
				}
				key := '${m.name}:${m.descriptor}'
				if seen[key] {
					continue
				}
				seen[key] = true
				out << ProxyMethod{
					mi: core.MethodInfo{
						access:     core.acc_public
						name:       m.name
						descriptor: m.descriptor
						desc:       m.desc
					}
					decl: cur
				}
			}
			for i in cur.interfaces {
				queue << i
			}
		}
	}
	return out
}

// proxy_make_stub builds the dispatching native for one proxied method:
// box args, dispatch handler.invoke(proxy, methodMirror, args), unbox result.
fn proxy_make_stub(decl_rc &core.RuntimeClass, nm string, dd string) core.NativeFn {
	return fn [decl_rc, nm, dd] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
		handler := proxy_handler_for(mut vm, ctx.receiver)!
		mmirror := reflect_alloc_member(mut vm, 'java/lang/reflect/Method', decl_rc, nm, dd, core.acc_public | core.acc_final)!
		md := core.parse_method_descriptor(dd)!
		mut boxed := []core.JavaValue{}
		for i, a in args {
			boxed << reflect_box(mut vm, a, md.args[i])!
		}
		arr := vm.alloc_array(.reference, 'Ljava/lang/Object;', boxed.len)!
		mut ao := vm.heap(arr)!
		for i, b in boxed {
			ao.arr[i] = b
		}
		hcls := vm.heap(handler)!
		ret := vm.invoke_virtual_dispatch(handler, hcls.class_name, none, 'invoke',
			'(Ljava/lang/Object;Ljava/lang/reflect/Method;[Ljava/lang/Object;)Ljava/lang/Object;', [
				core.reference_value(ctx.receiver),
				core.reference_value(mmirror),
				core.reference_value(arr),
			], mut ctx.thread)!
		if md.ret == 'V' {
			return core.void_value()
		}
		if core.is_null(ret) {
			return core.null_value()
		}
		return reflect_unbox_arg(mut vm, mut ctx.thread, ret, md.ret, 0)!
	}
}

fn register_proxy(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/lang/reflect/InvocationHandler', []string{}))
	vm.register_jdk_class(
		name:    'java/lang/reflect/Proxy'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('newProxyInstance', '(Ljava/lang/ClassLoader;[Ljava/lang/Class;Ljava/lang/reflect/InvocationHandler;)Ljava/lang/Object;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					if core.is_null(args[1]) || core.is_null(args[2]) {
						return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'proxy interfaces or handler')
					}
					mut iface_names := []string{}
					ia := vm.heap(args[1].ref)!
					for e in ia.arr {
						if core.is_null(e) {
							return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'null interface')
						}
						io := vm.heap(e.ref)!
						iface_names << io.mirror_of
					}
					vm.inner.juc_sync.lock()
					idx := vm.inner.next_proxy_idx
					vm.inner.next_proxy_idx++
					vm.inner.juc_sync.unlock()
					cls := '$Proxy${idx}'
					pms := proxy_collect_iface_methods(mut vm, iface_names)!
					mut stubs := []core.JdkMethod{}
					for pm in pms {
						stubs << core.jdk_method(pm.mi.name, pm.mi.descriptor, proxy_make_stub(pm.decl, pm.mi.name, pm.mi.descriptor))
					}
					// Object overrides forward to the handler like HotSpot's
					// $Proxy does
					obj_rc := vm.resolve_class('java/lang/Object')!
					for od in ['toString:()Ljava/lang/String;', 'hashCode:()I', 'equals:(Ljava/lang/Object;)Z'] {
						parts := od.split(':')
						stubs << core.jdk_method(parts[0], parts[1], proxy_make_stub(obj_rc, parts[0], parts[1]))
					}
					vm.register_jdk_class(
						name:    cls
						super_c: 'java/lang/reflect/Proxy'
						ifaces:  iface_names
						methods: stubs
					)
					ref := vm.alloc_instance(cls, 0)!
					vm.inner.juc_sync.lock()
					vm.inner.proxy_handlers[ref.id] = args[2].ref
					vm.inner.juc_sync.unlock()
					return core.reference_value(ref)
				}),
			core.jdk_method('getInvocationHandler', '(Ljava/lang/Object;)Ljava/lang/reflect/InvocationHandler;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					if core.is_null(args[0]) {
						return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'proxy')
					}
					h := proxy_handler_for(mut vm, args[0].ref) or {
						return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'not a proxy instance')
					}
					return core.reference_value(h)
				}),
			core.jdk_method('isProxyClass', '(Ljava/lang/Class;)Z',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					if core.is_null(args[0]) {
						return core.bool_value(false)
					}
					o := vm.heap(args[0].ref)!
					return core.bool_value(o.mirror_of.starts_with('$Proxy'))
				}),
		]
	)
}
