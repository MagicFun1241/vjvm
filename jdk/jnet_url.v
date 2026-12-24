module jdk

import vjvm.core
import os

// java.net Phase A: URL parsing + file: openStream/openConnection (http:
// connections land in Phase D via net_http.v), parse-only URI, and
// URLClassLoader over file: URLs.

// class_resource_name resolves a Class-relative resource name to an
// absolute one ('/'-prefixed names are already absolute).
pub fn class_resource_name(cls_name string, name string) string {
	if name.starts_with('/') {
		return name[1..]
	}
	pkg := if slash := cls_name.last_index('/') { cls_name[..slash] } else { '' }
	if pkg.len > 0 {
		return pkg + '/' + name
	}
	return name
}

// url_parse splits "scheme://[host[:port]][/path][?query][#fragment]" (also
// scheme:path for file-style URLs without authority).
fn url_parse(s string) !(string, string, i64, string, string, string) {
	mut scheme := ''
	mut rest := s
	if idx := s.index('://') {
		scheme = s[..idx]
		rest = s[idx + 3..]
	} else {
		i := s.index(':') or {
			return core.VmError{ kind: .runtime, message: 'no protocol: ${s}', offset: -1 }
		}
		scheme = s[..i]
		rest = s[i + 1..]
	}
	mut frag := ''
	if i := rest.index('#') {
		frag = rest[i + 1..]
		rest = rest[..i]
	}
	mut query := ''
	if i := rest.index('?') {
		query = rest[i + 1..]
		rest = rest[..i]
	}
	mut host := ''
	mut port := i64(-1)
	mut path := rest
	if scheme != 'file' {
		if slash := rest.index('/') {
			authority := rest[..slash]
			path = rest[slash..]
			if authority.len > 0 {
				at := authority.last_index(':') or { -1 }
				if at > 0 {
					host = authority[..at]
					port = authority[at + 1..].i64()
				} else {
					host = authority
				}
			}
		}
	}
	return scheme, host, port, path, query, frag
}

// url_fill parses s into the given java/net/URL instance's slots.
fn url_fill(mut vm core.Vm, mut ts &core.ThreadState, recv core.ObjectRef, s string) ! {
	scheme, host, port, path, query, frag := url_parse(s) or {
		return vm.throw_java(mut ts, 'java/net/MalformedURLException', s)
	}
	rc := vm.resolve_class('java/net/URL')!
	mut sp := core.null_value()
	if scheme.len > 0 {
		sp = vm.new_java_string(core.string_to_units(scheme))!
	}
	vm.set_inst_slot(rc, recv, 'protocol:Ljava/lang/String;', sp)!
	mut sh := core.null_value()
	if host.len > 0 {
		sh = vm.new_java_string(core.string_to_units(host))!
	}
	vm.set_inst_slot(rc, recv, 'host:Ljava/lang/String;', sh)!
	vm.set_inst_slot(rc, recv, 'port:I', core.int_value(int(port)))!
	mut full_file := path
	if query.len > 0 {
		full_file = path + '?' + query
	}
	fsv := vm.new_java_string(core.string_to_units(full_file)) or { return err }
	vm.set_inst_slot(rc, recv, 'file:Ljava/lang/String;', fsv) or { return err }
	mut sr := core.null_value()
	if frag.len > 0 {
		sr = vm.new_java_string(core.string_to_units(frag)) or { core.null_value() }
	}
	vm.set_inst_slot(rc, recv, 'ref:Ljava/lang/String;', sr) or { return err }
}

fn url_field(mut vm core.Vm, recv core.ObjectRef, key string) !string {
	rc := vm.resolve_class('java/net/URL')!
	v := vm.inst_slot(rc, recv, key) or { return '' }
	return vm.string_of(v) or { '' }
}

fn register_net_url(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_class('java/net/MalformedURLException', 'java/io/IOException'))
	vm.register_jdk_class(core.jdk_class('java/net/URISyntaxException', 'java/lang/Exception'))
	vm.register_jdk_class(
		name:    'java/net/URL'
		super_c: 'java/lang/Object'
		fields:  [
			core.jdk_field('protocol', 'Ljava/lang/String;'),
			core.jdk_field('host', 'Ljava/lang/String;'),
			core.jdk_field('port', 'I'),
			core.jdk_field('file', 'Ljava/lang/String;'),
			core.jdk_field('ref', 'Ljava/lang/String;'),
		]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of(args[0]) or { '' }
				url_fill(mut vm, mut ctx.thread, ctx.receiver, s) or { return err }
				return core.void_value()
			}),
			core.jdk_method('getProtocol', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := url_field(mut vm, ctx.receiver, 'protocol:Ljava/lang/String;') or { return err }
				return vm.new_java_string(core.string_to_units(p))!
			}),
			core.jdk_method('getHost', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := url_field(mut vm, ctx.receiver, 'host:Ljava/lang/String;') or { return err }
				return vm.new_java_string(core.string_to_units(p))!
			}),
			core.jdk_method('getPort', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URL')!
				return vm.inst_slot(rc, ctx.receiver, 'port:I') or { return core.int_value(-1) }
			}),
			core.jdk_method('getDefaultPort', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(-1)
			}),
			core.jdk_method('getFile', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := url_field(mut vm, ctx.receiver, 'file:Ljava/lang/String;') or { return err }
				return vm.new_java_string(core.string_to_units(p))!
			}),
			core.jdk_method('getPath', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := url_field(mut vm, ctx.receiver, 'file:Ljava/lang/String;') or { return err }
				path := if q := p.index('?') { p[..q] } else { p }
				return vm.new_java_string(core.string_to_units(path))!
			}),
			core.jdk_method('getQuery', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := url_field(mut vm, ctx.receiver, 'file:Ljava/lang/String;') or { return err }
				if q := p.index('?') {
					return vm.new_java_string(core.string_to_units(p[q + 1..]))!
				}
				return core.null_value()
			}),
			core.jdk_method('getRef', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				p := url_field(mut vm, ctx.receiver, 'ref:Ljava/lang/String;') or { return err }
				if p.len == 0 {
					return core.null_value()
				}
				return vm.new_java_string(core.string_to_units(p))!
			}),
			core.jdk_method('toExternalForm', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				scheme := url_field(mut vm, ctx.receiver, 'protocol:Ljava/lang/String;') or { return err }
				host := url_field(mut vm, ctx.receiver, 'host:Ljava/lang/String;') or { return err }
				file := url_field(mut vm, ctx.receiver, 'file:Ljava/lang/String;') or { return err }
				frag := url_field(mut vm, ctx.receiver, 'ref:Ljava/lang/String;') or { return err }
				rc := vm.resolve_class('java/net/URL')!
				pv := vm.inst_slot(rc, ctx.receiver, 'port:I') or { core.int_value(-1) }
				mut out := scheme + ':'
				if scheme != 'file' {
					out += '//' + host
					if pv.i > 0 {
						out += ':${pv.i}'
					}
				}
				out += file
				if frag.len > 0 {
					out += '#' + frag
				}
				return vm.new_java_string(core.string_to_units(out)) or { return err }
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return vm.invoke_virtual_dispatch(ctx.receiver, 'java/net/URL', none, 'toExternalForm', '()Ljava/lang/String;', [], mut ctx.thread) or { return err }
			}),
			core.jdk_method('openStream', '()Ljava/io/InputStream;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				scheme := url_field(mut vm, ctx.receiver, 'protocol:Ljava/lang/String;') or { return err }
				if scheme == 'file' {
					file := url_field(mut vm, ctx.receiver, 'file:Ljava/lang/String;') or { return err }
					clean := if file.len > 2 && file[0] == `/` && file[2] == `:` { file[1..] } else { file }
					data := os.read_bytes(clean) or {
						return vm.throw_java(mut ctx.thread, 'java/io/FileNotFoundException', clean)
					}
					return vm.make_byte_array_stream(data, mut ctx.thread) or { return err }
				}
				return vm.throw_java(mut ctx.thread, 'java/lang/UnsupportedOperationException', 'openStream for ${scheme}: use HttpURLConnection')
			}),
			core.jdk_method('openConnection', '()Ljava/net/URLConnection;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				ref := vm.alloc_instance('java/net/URLConnection', 1)!
				rc := vm.resolve_class('java/net/URLConnection')!
				vm.set_inst_slot(rc, ref, 'url:Ljava/net/URL;', core.reference_value(ctx.receiver))!
				return core.reference_value(ref)
			}),
		]
	)
	vm.register_jdk_class(
		name:    'java/net/URLConnection'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('url', 'Ljava/net/URL;')]
		methods: [
			core.jdk_method('getURL', '()Ljava/net/URL;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URLConnection')!
				return vm.inst_slot(rc, ctx.receiver, 'url:Ljava/net/URL;') or { return core.null_value() }
			}),
		]
	)
	// URI (parse-only surface)
	vm.register_jdk_class(
		name:    'java/net/URI'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('str', 'Ljava/lang/String;')]
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URI')!
				vm.set_inst_slot(rc, ctx.receiver, 'str:Ljava/lang/String;', args[0])!
				return core.void_value()
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URI')!
				return vm.inst_slot(rc, ctx.receiver, 'str:Ljava/lang/String;') or { return core.null_value() }
			}),
			core.jdk_method('getScheme', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URI')!
				v := vm.inst_slot(rc, ctx.receiver, 'str:Ljava/lang/String;') or { return core.null_value() }
				s := vm.string_of(v) or { return core.null_value() }
				if i := s.index(':') {
					return vm.new_java_string(core.string_to_units(s[..i]))!
				}
				return core.null_value()
			}),
			core.jdk_method('getPath', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URI')!
				v := vm.inst_slot(rc, ctx.receiver, 'str:Ljava/lang/String;') or { return core.null_value() }
				s := vm.string_of(v) or { return core.null_value() }
				mut rest := s
				if i := s.index('://') {
					rest = s[i + 3..]
					if j := rest.index('/') {
						rest = rest[j..]
					} else {
						rest = ''
					}
				}
				if i := rest.index('?') {
					rest = rest[..i]
				}
				if i := rest.index('#') {
					rest = rest[..i]
				}
				return vm.new_java_string(core.string_to_units(rest))!
			}),
			core.jdk_method('toURL', '()Ljava/net/URL;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/net/URI')!
				v := vm.inst_slot(rc, ctx.receiver, 'str:Ljava/lang/String;') or { return core.null_value() }
				s := vm.string_of(v) or { return core.null_value() }
				ref := vm.alloc_instance('java/net/URL', 5)!
				url_fill(mut vm, mut ctx.thread, ref, s) or { return err }
				return core.reference_value(ref)
			}),
		]
	)
	register_url_class_loader(mut vm)
}

// register_url_class_loader: URLClassLoader over file: URLs / paths.
fn register_url_class_loader(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_class('java/security/SecureClassLoader', 'java/lang/ClassLoader'))
	vm.register_jdk_class(
		name:    'java/net/URLClassLoader'
		super_c: 'java/security/SecureClassLoader'
		methods: [
			core.jdk_method('<init>', '([Ljava/net/URL;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				url_cl_init(mut vm, ctx.receiver, args[0], core.null_value()) or { return err }
				return core.void_value()
			}),
			core.jdk_method('<init>', '([Ljava/net/URL;Ljava/lang/ClassLoader;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				url_cl_init(mut vm, ctx.receiver, args[0], args[1]) or { return err }
				return core.void_value()
			}),
			core.jdk_method('findResource', '(Ljava/lang/String;)Ljava/net/URL;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				name := vm.string_of(args[0]) or { return core.null_value() }
				if mut l := vm.loader_for(ctx.receiver.id) {
					if data := l.resource_bytes(name) {
						_ = data
						ref := vm.alloc_instance('java/net/URL', 5)!
						rc := vm.resolve_class('java/net/URL')!
						vm.set_inst_slot(rc, ref, 'protocol:Ljava/lang/String;', vm.new_java_string(core.string_to_units('file'))!)!
						vm.set_inst_slot(rc, ref, 'file:Ljava/lang/String;', args[0])!
						return core.reference_value(ref)
					}
				}
				return core.null_value()
			}),
		]
	)
}

// url_cl_init converts file: URL entries to paths and initializes the
// V-side loader (same plumbing as java/lang/ClassLoader <init>).
fn url_cl_init(mut vm core.Vm, recv core.ObjectRef, urls core.JavaValue, parent core.JavaValue) ! {
	mut paths := []string{}
	if !core.is_null(urls) {
		ao := vm.heap(urls.ref)!
		for e in ao.arr {
			if core.is_null(e) {
				continue
			}
			mut p := url_field(mut vm, e.ref, 'file:Ljava/lang/String;') or { continue }
			// file: URLs carry a leading slash before drive letters on
			// Windows (file:/C:/x → C:/x); for relative paths the leading
			// slash breaks resolution — prefer whichever exists
			if p.starts_with('/') {
				if p.len > 2 && p[2] == `:` {
					p = p[1..]
				} else if os.exists(p[1..]) || !os.exists(p) {
					p = p[1..]
				}
			}
			paths << p
		}
	}
	arr := vm.alloc_array(.reference, 'Ljava/lang/String;', paths.len)!
	mut ao := vm.heap(arr)!
	for i, p in paths {
		ao.arr[i] = vm.new_java_string(core.string_to_units(p)) or { core.null_value() }
	}
	vm.loader_init(recv, core.reference_value(arr), parent) or { return err }
}
