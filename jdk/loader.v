module jdk

import vjvm.core

// java.lang.ClassLoader instances. Each instance owns a V-side ClassLoader
// built from the paths given at construction; the registry lives in
// VmState.loaders keyed by the instance's object id. Class resolution is
// parent-first (shared platform namespace wins, then the loader's private
// namespace, then its bytes) — see core.resolve_class_for.

fn register_classloader(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/ClassLoader'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '([Ljava/lang/String;)V',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					vm.loader_init(ctx.receiver, args[0], core.null_value())!
					return core.void_value()
				}),
			core.jdk_method('<init>', '([Ljava/lang/String;Ljava/lang/ClassLoader;)V',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					vm.loader_init(ctx.receiver, args[0], args[1])!
					return core.void_value()
				}),
			core.jdk_method('loadClass', '(Ljava/lang/String;)Ljava/lang/Class;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
					name := vm.string_of(args[0]) or {
						return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'class name')
					}
					rc := vm.resolve_class_for(ctx.receiver.id, name.replace('.', '/')) or {
						return vm.throw_java(mut ctx.thread, 'java/lang/ClassNotFoundException', name)
					}
					return core.reference_value(rc.mirror)
				}),
			core.jdk_method('getParent', '()Ljava/lang/ClassLoader;',
				fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					vm.inner.juc_sync.lock()
					defer {
						vm.inner.juc_sync.unlock()
					}
					if p := vm.inner.loader_parent[ctx.receiver.id] {
						if p.id != 0 {
							return core.reference_value(p)
						}
					}
					return core.null_value()
				}),
			core.jdk_method('getResource', '(Ljava/lang/String;)Ljava/net/URL;',
				fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					return core.null_value()
				}),
		]
	)
}
