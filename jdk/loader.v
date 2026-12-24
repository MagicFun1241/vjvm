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
			core.jdk_method('getResource', '(Ljava/lang/String;)Ljava/net/URL;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				name := vm.string_of(args[0]) or { return core.null_value() }
				data := vm.resource_on_loader(ctx.receiver, name) or { return core.null_value() }
				ref := vm.alloc_instance('java/net/URL', 5) or { return err }
				rc := vm.resolve_class('java/net/URL') or { return err }
				proto := vm.new_java_string(core.string_to_units('file')) or { return err }
				fname := vm.new_java_string(core.string_to_units(name)) or { return err }
				vm.set_inst_slot(rc, ref, 'protocol:Ljava/lang/String;', proto) or { return err }
				vm.set_inst_slot(rc, ref, 'file:Ljava/lang/String;', fname) or { return err }
				_ = data
				return core.reference_value(ref)
			}),
			core.jdk_method('getResourceAsStream', '(Ljava/lang/String;)Ljava/io/InputStream;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				name := vm.string_of(args[0]) or { return core.null_value() }
				data := vm.resource_on_loader(ctx.receiver, name) or { return core.null_value() }
				return vm.make_byte_array_stream(data, mut ctx.thread) or { return err }
			}),
			core.jdk_method('getSystemResource', '(Ljava/lang/String;)Ljava/net/URL;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				name := vm.string_of(args[0]) or { return core.null_value() }
				data := vm.resource_on_loader(core.null_ref, name) or { return core.null_value() }
				ref := vm.alloc_instance('java/net/URL', 5) or { return err }
				rc := vm.resolve_class('java/net/URL') or { return err }
				proto := vm.new_java_string(core.string_to_units('file')) or { return err }
				fname := vm.new_java_string(core.string_to_units(name)) or { return err }
				vm.set_inst_slot(rc, ref, 'protocol:Ljava/lang/String;', proto) or { return err }
				vm.set_inst_slot(rc, ref, 'file:Ljava/lang/String;', fname) or { return err }
				_ = data
				return core.reference_value(ref)
			}),
			core.jdk_method('getSystemResourceAsStream', '(Ljava/lang/String;)Ljava/io/InputStream;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				name := vm.string_of(args[0]) or { return core.null_value() }
				data := vm.resource_on_loader(core.null_ref, name) or { return core.null_value() }
				return vm.make_byte_array_stream(data, mut ctx.thread) or { return err }
			}),
		]
	)
}

