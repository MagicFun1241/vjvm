module jdk

import vjvm.core
import os

// java.io Phase A core: ByteArrayInputStream, minimal File and
// FileInputStream/FileOutputStream (the Phase B extension completes the
// reader/writer hierarchy on top of these).

pub fn register_io2(mut vm core.Vm) ! {
	vm.register_jdk_class(core.jdk_class('java/io/OutputStream', 'java/lang/Object'))
	vm.register_jdk_class(core.jdk_class('java/io/FileNotFoundException', 'java/io/IOException'))
	register_byte_array_input_stream(mut vm)
	register_byte_array_input_stream(mut vm)
	register_file(mut vm)
	register_file_streams(mut vm)
}

// --------------------------------------------------------------------------
// ByteArrayInputStream
// --------------------------------------------------------------------------

fn register_byte_array_input_stream(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/io/ByteArrayInputStream'
		super_c: 'java/io/InputStream'
		methods: [
			core.jdk_method('<init>', '([B)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ao := vm.heap(args[0].ref) or { return err }
				mut data := []u8{}
				for e in ao.arr {
					data << u8(e.i)
				}
				_ = vm.bas_state_for(ctx.receiver, data)
				return core.void_value()
			}),
			core.jdk_method('<init>', '([BII)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ao := vm.heap(args[0].ref) or { return err }
				mut data := []u8{}
				for e in ao.arr {
					data << u8(e.i)
				}
				off := int(args[1].i)
				ln := int(args[2].i)
				if off < 0 || ln < 0 || off + ln > data.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/IndexOutOfBoundsException', 'off ${off} len ${ln} buf ${data.len}')
				}
				_ = vm.bas_state_for(ctx.receiver, data[off..off + ln])
				return core.void_value()
			}),
			core.jdk_method('read', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.bas_state_for(ctx.receiver, []u8{})
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				if st.pos >= st.data.len {
					return core.int_value(-1)
				}
				v := st.data[st.pos]
				st.pos++
				return core.int_value(int(v))
			}),
			core.jdk_method('read', '([B)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ln := vm.heap(args[0].ref) or { return err }
				alen := ln.arr.len
				return vm.invoke_virtual_dispatch(ctx.receiver, 'java/io/ByteArrayInputStream', none, 'read', '([BII)I', [
					args[0],
					core.int_value(0),
					core.int_value(alen),
				], mut ctx.thread) or { return err }
			}),
			core.jdk_method('read', '([BII)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.bas_state_for(ctx.receiver, []u8{})
				mut ao := vm.heap(args[0].ref) or { return err }
				off := int(args[1].i)
				mut ln := int(args[2].i)
				st.mu.lock()
				avail := st.data.len - st.pos
				if ln > avail {
					ln = avail
				}
				if ln <= 0 {
					st.mu.unlock()
					return core.int_value(-1)
				}
				for i := 0; i < ln; i++ {
					mut slot := ao.arr[off + i]
					slot.i = i64(st.data[st.pos + i])
					ao.arr[off + i] = slot
				}
				st.pos += ln
				st.mu.unlock()
				return core.int_value(ln)
			}),
			core.jdk_method('skip', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut st := vm.bas_state_for(ctx.receiver, []u8{})
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				avail := st.data.len - st.pos
				mut n := args[0].i
				if n > avail {
					n = avail
				}
				if n < 0 {
					n = 0
				}
				st.pos += int(n)
				return core.long_value(n)
			}),
			core.jdk_method('available', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut st := vm.bas_state_for(ctx.receiver, []u8{})
				st.mu.lock()
				defer {
					st.mu.unlock()
				}
				return core.int_value(st.data.len - st.pos)
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
		]
	)
}

// --------------------------------------------------------------------------
// File
// --------------------------------------------------------------------------

fn file_path_of(mut vm core.Vm, recv core.ObjectRef) !string {
	rc := vm.resolve_class('java/io/File')!
	pv := vm.inst_slot(rc, recv, 'path:Ljava/lang/String;') or {
		return core.VmError{ kind: .runtime, message: 'bad File', offset: -1 }
	}
	return vm.string_of(pv)!
}

fn register_file(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/io/File'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('path', 'Ljava/lang/String;')]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/io/File')!
				vm.set_inst_slot(rc, ctx.receiver, 'path:Ljava/lang/String;', args[0]) or { return err }
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/lang/String;Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				parent := vm.string_of(args[0]) or { '' }
				child := vm.string_of(args[1]) or { '' }
				sep := os.path_separator
				rc := vm.resolve_class('java/io/File')!
				mut p := parent
				if p.len > 0 && !p.ends_with(sep) {
					p += sep
				}
				psv := vm.new_java_string(core.string_to_units(p + child)) or { return err }
				vm.set_inst_slot(rc, ctx.receiver, 'path:Ljava/lang/String;', psv) or { return err }
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/io/File;Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				parent := file_path_of(mut vm, args[0].ref) or { '' }
				child := vm.string_of(args[1]) or { '' }
				sep := os.path_separator
				rc := vm.resolve_class('java/io/File')!
				mut p := parent
				if p.len > 0 && !p.ends_with(sep) {
					p += sep
				}
				psv := vm.new_java_string(core.string_to_units(p + child)) or { return err }
				vm.set_inst_slot(rc, ctx.receiver, 'path:Ljava/lang/String;', psv) or { return err }
				return core.void_value()
			}),
			core.jdk_method('getPath', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return vm.new_java_string(core.string_to_units(p)) or { return err }
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return vm.new_java_string(core.string_to_units(p)) or { return err }
			}),
			core.jdk_method('exists', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return core.bool_value(os.exists(p))
			}),
			core.jdk_method('isDirectory', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return core.bool_value(os.is_dir(p))
			}),
			core.jdk_method('isFile', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return core.bool_value(os.is_file(p))
			}),
			core.jdk_method('length', '()J', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return core.long_value(os.file_size(p))
			}),
			core.jdk_method('mkdir', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				os.mkdir(p) or { return core.bool_value(false) }
				return core.bool_value(true)
			}),
			core.jdk_method('mkdirs', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				os.mkdir_all(p) or { return core.bool_value(false) }
				return core.bool_value(true)
			}),
			core.jdk_method('delete', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				if os.is_dir(p) {
					os.rmdir(p) or { return core.bool_value(false) }
					return core.bool_value(true)
				}
				os.rm(p) or { return core.bool_value(false) }
				return core.bool_value(true)
			}),
			core.jdk_method('renameTo', '(Ljava/io/File;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				t := file_path_of(mut vm, args[0].ref) or { return err }
				os.mv(p, t) or { return core.bool_value(false) }
				return core.bool_value(true)
			}),
			core.jdk_method('createNewFile', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				if os.exists(p) {
					return core.bool_value(false)
				}
				mut f := os.create(p) or { return core.bool_value(false) }
				f.close()
				return core.bool_value(true)
			}),
			core.jdk_method('getAbsolutePath', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				absp := os.abs_path(p)
				return vm.new_java_string(core.string_to_units(absp)) or { return err }
			}),
			core.jdk_method('getParent', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				parent := os.dir(p)
				if parent == p {
					return core.null_value()
				}
				return vm.new_java_string(core.string_to_units(parent)) or { return err }
			}),
			core.jdk_method('getName', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				return vm.new_java_string(core.string_to_units(os.file_name(p))) or { return err }
			}),
			core.jdk_method('listFiles', '()[Ljava/io/File;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				mut names := os.ls(p) or { return core.null_value() }
				arr := vm.alloc_array(.reference, 'Ljava/io/File;', names.len) or { return err }
				mut ao := vm.heap(arr) or { return err }
				rc := vm.resolve_class('java/io/File')!
				for i, nm in names {
					fref := vm.alloc_instance('java/io/File', 1) or { return err }
					fsv := vm.new_java_string(core.string_to_units(os.join_path(p, nm))) or { return err }
					vm.set_inst_slot(rc, fref, 'path:Ljava/lang/String;', fsv) or { return err }
					ao.arr[i] = core.reference_value(fref)
				}
				return core.reference_value(arr)
			}),
			core.jdk_method('toURL', '()Ljava/net/URL;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, ctx.receiver) or { return err }
				ref := vm.alloc_instance('java/net/URL', 5) or { return err }
				sv := vm.new_java_string(core.string_to_units('file:/' + p.replace('\\', '/'))) or { return err }
				vm.invoke('java/net/URL', '<init>', '(Ljava/lang/String;)V', [
					core.reference_value(ref),
					sv,
				]) or { return err }
				return core.reference_value(ref)
			}),
		]
	)
}

// --------------------------------------------------------------------------
// FileInputStream / FileOutputStream
// --------------------------------------------------------------------------

// file_stream_of opens (once) and returns the host file behind a stream
// instance. The mut binding keeps the os.File reference live for the caller.
fn file_stream_of(mut vm core.Vm, recv core.ObjectRef, path string, write bool, mut ts &core.ThreadState) !&core.FileHandle {
	if existing := vm.file_stream_of_unlocked(recv) {
		return existing
	}
	if write {
		mut f := os.create(path) or {
			return vm.throw_java(mut ts, 'java/io/FileNotFoundException', path)
		}
		vm.file_stream_set(recv, f)
		return vm.file_stream_of_unlocked(recv) or {
			return core.VmError{ kind: .runtime, message: 'stream state lost', offset: -1 }
		}
	}
	mut f := os.open(path) or {
		return vm.throw_java(mut ts, 'java/io/FileNotFoundException', path)
	}
	vm.file_stream_set(recv, f)
	return vm.file_stream_of_unlocked(recv) or {
		return core.VmError{ kind: .runtime, message: 'stream state lost', offset: -1 }
	}
}

fn register_file_streams(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/io/FileInputStream'
		super_c: 'java/io/InputStream'
		methods: [
			core.jdk_method('<init>', '(Ljava/io/File;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, args[0].ref) or { return err }
				_ = file_stream_of(mut vm, ctx.receiver, p, false, mut ctx.thread) or { return err }
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				p := vm.string_of(args[0]) or { '' }
				_ = file_stream_of(mut vm, ctx.receiver, p, false, mut ctx.thread) or { return err }
				return core.void_value()
			}),
			core.jdk_method('read', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				fh := file_stream_of(mut vm, ctx.receiver, '', false, mut ctx.thread) or { return err }
				mut buf := [u8(0)]
				n := fh.f.read(mut buf) or { return core.int_value(-1) }
				if n <= 0 {
					return core.int_value(-1)
				}
				return core.int_value(int(buf[0]))
			}),
			core.jdk_method('read', '([B)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ln := vm.heap(args[0].ref) or { return err }
				alen := ln.arr.len
				return vm.invoke_virtual_dispatch(ctx.receiver, 'java/io/ByteArrayInputStream', none, 'read', '([BII)I', [
					args[0],
					core.int_value(0),
					core.int_value(alen),
				], mut ctx.thread) or { return err }
			}),
			core.jdk_method('read', '([BII)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				fh := file_stream_of(mut vm, ctx.receiver, '', false, mut ctx.thread) or { return err }
				mut ao := vm.heap(args[0].ref) or { return err }
				off := int(args[1].i)
				ln := int(args[2].i)
				if ln <= 0 {
					return core.int_value(0)
				}
				mut buf := []u8{len: ln}
				n := fh.f.read(mut buf) or { return core.int_value(-1) }
				if n <= 0 {
					return core.int_value(-1)
				}
				for i := 0; i < n; i++ {
					mut slot := ao.arr[off + i]
					slot.i = i64(buf[i])
					ao.arr[off + i] = slot
				}
				return core.int_value(n)
			}),
			core.jdk_method('skip', '(J)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				fh := file_stream_of(mut vm, ctx.receiver, '', false, mut ctx.thread) or { return err }
				fh.f.seek(args[0].i, os.SeekMode.start) or { return core.long_value(0) }
				return args[0]
			}),
			core.jdk_method('available', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(0)
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut h := vm.file_stream_take(ctx.receiver) {
					h.f.close()
				}
				return core.void_value()
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/io/FileOutputStream'
		super_c: 'java/io/OutputStream'
		methods: [
			core.jdk_method('<init>', '(Ljava/io/File;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				p := file_path_of(mut vm, args[0].ref) or { return err }
				_ = file_stream_of(mut vm, ctx.receiver, p, true, mut ctx.thread) or { return err }
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				p := vm.string_of(args[0]) or { '' }
				_ = file_stream_of(mut vm, ctx.receiver, p, true, mut ctx.thread) or { return err }
				return core.void_value()
			}),
			core.jdk_method('write', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				fh := file_stream_of(mut vm, ctx.receiver, '', true, mut ctx.thread) or { return err }
				fh.f.write([u8(args[0].i & 0xFF)]) or { return err }
				return core.void_value()
			}),
			core.jdk_method('write', '([B)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ao := vm.heap(args[0].ref) or { return err }
				alen := ao.arr.len
				return vm.invoke('java/io/FileOutputStream', 'write', '([BII)V', [
					core.reference_value(ctx.receiver),
					args[0],
					core.int_value(0),
					core.int_value(alen),
				]) or { return err }
			}),
			core.jdk_method('write', '([BII)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				fh := file_stream_of(mut vm, ctx.receiver, '', true, mut ctx.thread) or { return err }
				ao := vm.heap(args[0].ref) or { return err }
				off := int(args[1].i)
				ln := int(args[2].i)
				mut buf := []u8{len: ln}
				for i := 0; i < ln; i++ {
					buf[i] = u8(ao.arr[off + i].i & 0xFF)
				}
				fh.f.write(buf) or { return err }
				return core.void_value()
			}),
			core.jdk_method('close', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				if mut h := vm.file_stream_take(ctx.receiver) {
					h.f.close()
				}
				return core.void_value()
			}),
		]
	)
}
