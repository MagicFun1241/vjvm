module jdk

import vjvm.core
import os

// java.net.ServerSocket / java.net.Socket over the core.jnet TCP bridge.
// Byte transfers go through SocketInputStream/SocketOutputStream wrappers
// and Socket.getInputStream/getOutputStream.

pub fn register_net_sockets(mut vm core.Vm) ! {
	// ---- ServerSocket ----
	vm.register_jdk_class(
		name:    'java/net/ServerSocket'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.jnet_listen(ctx.receiver, '0.0.0.0', int(args[0].i)) or { return err }
				return core.void_value()
			}),
			core.jdk_method('<init>', '(IILjava/net/InetAddress;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.jnet_listen(ctx.receiver, '0.0.0.0', int(args[0].i)) or { return err }
				return core.void_value()
			}),
			core.jdk_method('accept', '()Ljava/net/Socket;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				sref := vm.jnet_accept(ctx.receiver) or {
					return vm.throw_java(mut ctx.thread, 'java/net/SocketException', 'accept failed')
				}
				return core.reference_value(sref)
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.jnet_close(ctx.receiver) or { return err }
				return core.void_value()
			}),
			core.jdk_method('isClosed', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if h := vm.jnet_get(ctx.receiver) {
					_ = h
					return core.bool_value(false)
				}
				return core.bool_value(true)
			}),
			core.jdk_method('getLocalPort', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(0)
			}),
		]
	)
	// ---- Socket ----
	vm.register_jdk_class(
		name:    'java/net/Socket'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/String;I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				host := vm.string_of(args[0]) or { '127.0.0.1' }
				vm.jnet_connect(ctx.receiver, host, int(args[1].i)) or { return err }
				return core.void_value()
			}),
			core.jdk_method('getInputStream', '()Ljava/io/InputStream;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				h := vm.jnet_get(ctx.receiver) or {
					return vm.throw_java(mut ctx.thread, 'java/net/SocketException', 'socket closed')
				}
				ref := vm.alloc_instance('java/net/Socket$SocketInputStream', 1) or { return err }
				rc := vm.resolve_class('java/net/Socket$SocketInputStream') or { return err }
				usv := vm.new_java_string(core.string_to_units('socket')) or { return err }
				vm.set_inst_slot(rc, ref, 'owner:Ljava/lang/String;', usv) or { return err }
				vm.jnet_bind_stream(ref, ctx.receiver, h)
				return core.reference_value(ref)
			}),
			core.jdk_method('getOutputStream', '()Ljava/io/OutputStream;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				h := vm.jnet_get(ctx.receiver) or {
					return vm.throw_java(mut ctx.thread, 'java/net/SocketException', 'socket closed')
				}
				ref := vm.alloc_instance('java/net/Socket$SocketOutputStream', 1) or { return err }
				rc := vm.resolve_class('java/net/Socket$SocketOutputStream') or { return err }
				usv := vm.new_java_string(core.string_to_units('socket')) or { return err }
				vm.set_inst_slot(rc, ref, 'owner:Ljava/lang/String;', usv) or { return err }
				vm.jnet_bind_stream(ref, ctx.receiver, h)
				return core.reference_value(ref)
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.jnet_close(ctx.receiver) or { return err }
				return core.void_value()
			}),
			core.jdk_method('isClosed', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if h := vm.jnet_get(ctx.receiver) {
					_ = h
					return core.bool_value(false)
				}
				return core.bool_value(true)
			}),
			core.jdk_method('setSoTimeout', '(I)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('setTcpNoDelay', '(Z)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('getOutputStream2', '()Ljava/io/OutputStream;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.null_value()
			}),
		]
	)
	// stream views over a socket (owner slot names the socket object)
	vm.register_jdk_class(
		name:    'java/net/Socket$SocketInputStream'
		super_c: 'java/io/InputStream'
		fields:  [core.jdk_field('owner', 'Ljava/lang/String;')]
		methods: [
			core.jdk_method('read', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut ts := ctx.thread
				r := vm.jnet_read_byte_ts(ctx.receiver, mut ts) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'read failed: ${err.msg()}')
				}
				return core.int_value(r)
			}),
			core.jdk_method('read', '([B)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ao := vm.heap(args[0].ref) or { return err }
				ln := ao.arr.len
				if ln <= 0 {
					return core.int_value(0)
				}
				mut buf := []u8{len: ln}
				n := vm.jnet_read_bulk(ctx.receiver, mut buf) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'read failed: ${err.msg()}')
				}
				if n <= 0 {
					return core.int_value(-1)
				}
				for i := 0; i < n; i++ {
					mut slot := ao.arr[i]
					slot.i = i64(buf[i])
					ao.arr[i] = slot
				}
				return core.int_value(n)
			}),
			core.jdk_method('read', '([BII)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				off := int(args[1].i)
				ln := int(args[2].i)
				if ln <= 0 {
					return core.int_value(0)
				}
				mut buf := []u8{len: ln}
				n := vm.jnet_read_bulk(ctx.receiver, mut buf) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'read failed: ${err.msg()}')
				}
				if n <= 0 {
					return core.int_value(-1)
				}
				mut ao := vm.heap(args[0].ref) or { return err }
				for i := 0; i < n; i++ {
					mut slot := ao.arr[off + i]
					slot.i = i64(buf[i])
					ao.arr[off + i] = slot
				}
				return core.int_value(n)
			}),
			core.jdk_method('available', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(vm.jnet_available(ctx.receiver) or { return err })
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/net/Socket$SocketOutputStream'
		super_c: 'java/io/OutputStream'
		fields:  [core.jdk_field('owner', 'Ljava/lang/String;')]
		methods: [
			core.jdk_method('write', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ts := ctx.thread
				vm.jnet_write_ts(ctx.receiver, [u8(args[0].i & 0xFF)], mut ts) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'write failed: ${err.msg()}')
				}
				return core.void_value()
			}),
			core.jdk_method('write', '([BII)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ts := ctx.thread
				ao := vm.heap(args[0].ref) or { return err }
				off := int(args[1].i)
				ln := int(args[2].i)
				vm.jnet_write_slots_ts(ctx.receiver, ao.arr, off, ln, mut ts) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'write failed: ${err.msg()}')
				}
				return core.void_value()
			}),
			core.jdk_method('write', '([B)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ts := ctx.thread
				ao := vm.heap(args[0].ref) or { return err }
				vm.jnet_write_slots_ts(ctx.receiver, ao.arr, 0, ao.arr.len, mut ts) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'write failed: ${err.msg()}')
				}
				return core.void_value()
			}),
			core.jdk_method('flush', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut ts := ctx.thread
				vm.jnet_force_flush_ts(ctx.receiver, mut ts) or {
					return vm.throw_java(mut ctx.thread, 'java/io/IOException', 'flush failed: ${err.msg()}')
				}
				return core.void_value()
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
		]
	)
	register_inet_address(mut vm)
}

fn register_inet_address(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/net/InetAddress'
		super_c: 'java/lang/Object'
		methods: [
			core.jdk_method('getByName', '(Ljava/lang/String;)Ljava/net/InetAddress;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/net/InetAddress', 0) or { return err }
				return core.reference_value(ref)
			}),
			core.jdk_method('getHostAddress', '()Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string(core.string_to_units('127.0.0.1')) or { return err }
			}),
		]
	)
	vm.register_jdk_class(core.jdk_class('java/net/SocketException', 'java/io/IOException'))
	vm.register_jdk_class(core.jdk_class('java/net/SocketTimeoutException', 'java/io/InterruptedIOException'))
}
