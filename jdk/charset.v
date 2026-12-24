module jdk

import vjvm.core

// java.nio.charset: Charset/StandardCharsets shapes over core.charset codecs,
// and the String <-> bytes charset constructors.

fn charset_units(name string) []u16 {
	return core.string_to_units(name)
}

pub fn register_charset(mut vm core.Vm) ! {
	vm.register_jdk_class(
		name:    'java/nio/charset/Charset'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('name', 'Ljava/lang/String;')]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/nio/charset/Charset')!
				vm.set_inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;', args[0]) or { return err }
				return core.void_value()
			}),
			core.jdk_method('name', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/nio/charset/Charset')!
				return vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return core.null_value() }
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/nio/charset/Charset')!
				return vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return core.null_value() }
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/nio/charset/StandardCharsets'
		super_c: 'java/lang/Object'
		fields:  [
			core.jdk_static_field('UTF_8', 'Ljava/nio/charset/Charset;'),
			core.jdk_static_field('US_ASCII', 'Ljava/nio/charset/Charset;'),
			core.jdk_static_field('ISO_8859_1', 'Ljava/nio/charset/Charset;'),
			core.jdk_static_field('UTF_16', 'Ljava/nio/charset/Charset;'),
			core.jdk_static_field('UTF_16LE', 'Ljava/nio/charset/Charset;'),
			core.jdk_static_field('UTF_16BE', 'Ljava/nio/charset/Charset;'),
		]
		init: fn (mut vm core.Vm, mut rc &core.RuntimeClass) ! {
			for pair in [['UTF_8', 'UTF-8'], ['US_ASCII', 'US-ASCII'], ['ISO_8859_1', 'ISO-8859-1'],
				['UTF_16', 'UTF-16'], ['UTF_16LE', 'UTF-16LE'], ['UTF_16BE', 'UTF-16BE']] {
				ref := vm.alloc_instance('java/nio/charset/Charset', 1) or { continue }
				crc := vm.resolve_class('java/nio/charset/Charset') or { continue }
				sv := vm.new_java_string(core.string_to_units(pair[1])) or { continue }
				vm.set_inst_slot(crc, ref, 'name:Ljava/lang/String;', sv) or { continue }
				vm.set_static_slot_rc(mut rc, pair[0], core.reference_value(ref)) or { continue }
			}
		}
	)
	vm.register_native('java/nio/charset/Charset', 'forName', '(Ljava/lang/String;)Ljava/nio/charset/Charset;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			name := vm.string_of(args[0]) or { '' }
			if _ := core.normalize_charset_name(name) {
			} else {
				return vm.throw_java(mut ctx.thread, 'java/nio/charset/UnsupportedCharsetException', name)
			}
			ref := vm.alloc_instance('java/nio/charset/Charset', 1) or { return err }
			rc := vm.resolve_class('java/nio/charset/Charset') or { return err }
			sv := vm.new_java_string(core.string_to_units(name)) or { return err }
			vm.set_inst_slot(rc, ref, 'name:Ljava/lang/String;', sv) or { return err }
			return core.reference_value(ref)
		})
	vm.register_native('java/nio/charset/Charset', 'defaultCharset', '()Ljava/nio/charset/Charset;',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			utf8 := vm.new_java_string(core.string_to_units('UTF-8')) or { return err }
			return vm.invoke('java/nio/charset/Charset', 'forName', '(Ljava/lang/String;)Ljava/nio/charset/Charset;', [
				utf8,
			]) or { return err }
		})

	// charset-aware String constructors (default charset = UTF-8, as Java on
	// this surface; named variants route through core.charset)
		str_cto := fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue, name string) !core.JavaValue {
			ao := vm.heap(args[0].ref) or { return err }
			mut bytes := []u8{}
			for e in ao.arr {
				bytes << u8(e.i)
			}
			units := core.charset_decode(bytes, name, false) or {
				return vm.throw_java(mut ctx.thread, 'java/io/UnsupportedEncodingException', '${err}')
			}
			mut o := vm.heap(ctx.receiver) or { return err }
			o.kind = .string
			o.units = units
			return core.void_value()
		}
		_ = str_cto
		vm.register_native('java/lang/String', '<init>', '([BLjava/lang/String;)V',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				name := vm.string_of(args[1]) or { 'UTF-8' }
				ao := vm.heap(args[0].ref) or { return err }
				mut bytes := []u8{}
				for e in ao.arr {
					bytes << u8(e.i)
				}
				units := core.charset_decode(bytes, name, false) or {
					return vm.throw_java(mut ctx.thread, 'java/io/UnsupportedEncodingException', '${err}')
				}
				mut o := vm.heap(ctx.receiver) or { return err }
				o.kind = .string
				o.units = units
				return core.void_value()
			})
		vm.register_native('java/lang/String', '<init>', '([BLjava/nio/charset/Charset;)V',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				cs := vm.heap(args[1].ref) or { return err }
				name := vm.string_of(cs.slots[0]) or { 'UTF-8' }
				ao := vm.heap(args[0].ref) or { return err }
				mut bytes := []u8{}
				for e in ao.arr {
					bytes << u8(e.i)
				}
				units := core.charset_decode(bytes, name, false) or {
					return vm.throw_java(mut ctx.thread, 'java/nio/charset/UnsupportedCharsetException', name)
				}
				mut o := vm.heap(ctx.receiver) or { return err }
				o.kind = .string
				o.units = units
				return core.void_value()
			})
	vm.register_native('java/lang/String', '<init>', '([BII)V',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			ao := vm.heap(args[0].ref) or { return err }
			off := int(args[1].i)
			ln := int(args[2].i)
			mut bytes := []u8{}
			for i := 0; i < ln; i++ {
				bytes << u8(ao.arr[off + i].i)
			}
			mut o := vm.heap(ctx.receiver) or { return err }
			o.kind = .string
			o.units = core.string_to_units(bytes.bytestr())
			return core.void_value()
		})
	vm.register_native('java/lang/String', '<init>', '([BIILjava/lang/String;)V',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			ao := vm.heap(args[0].ref) or { return err }
			off := int(args[1].i)
			ln := int(args[2].i)
			mut bytes := []u8{}
			for i := 0; i < ln; i++ {
				bytes << u8(ao.arr[off + i].i)
			}
			name := vm.string_of(args[3]) or { 'UTF-8' }
			units := core.charset_decode(bytes, name, false) or {
				return vm.throw_java(mut ctx.thread, 'java/io/UnsupportedEncodingException', '${err}')
			}
			mut o := vm.heap(ctx.receiver) or { return err }
			o.kind = .string
			o.units = units
			return core.void_value()
		})
	// getBytes(String) / getBytes(Charset): replace the UTF-8-always stub
	vm.register_native('java/lang/String', 'getBytes', '(Ljava/lang/String;)[B',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			name := vm.string_of(args[0]) or { 'UTF-8' }
			o := vm.heap(ctx.receiver) or { return err }
			data := core.charset_encode(o.units, name) or {
				return vm.throw_java(mut ctx.thread, 'java/io/UnsupportedEncodingException', name)
			}
			return vm.make_byte_array(data, mut ctx.thread) or { return err }
		})
	vm.register_native('java/lang/String', 'getBytes', '(Ljava/nio/charset/Charset;)[B',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			cso := vm.heap(args[0].ref) or { return err }
			name := vm.string_of(cso.slots[0]) or { 'UTF-8' }
			o := vm.heap(ctx.receiver) or { return err }
			data := core.charset_encode(o.units, name) or {
				return vm.throw_java(mut ctx.thread, 'java/nio/charset/UnsupportedCharsetException', name)
			}
			return vm.make_byte_array(data, mut ctx.thread) or { return err }
		})
}
