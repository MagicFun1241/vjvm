module core

import os

pub enum LoaderEntryKind {
	directory
	jar
	jar_bytes
	bytes
}

pub struct LoaderEntry {
pub:
	kind LoaderEntryKind
	path string
	name string
	data []u8
}

// ClassLoader locates class-file bytes from directories, JARs and registered
// byte arrays. Delegation to a parent loader mirrors the JVM model.
pub struct ClassLoader {
pub mut:
	entries  []LoaderEntry
	parent   ?&ClassLoader
	cache    map[string][]u8
	jars     map[string]&JarFile
	jar_data map[string][]u8
}

// new_loader builds a ClassLoader from directory/JAR paths.
pub fn new_loader(paths []string) !&ClassLoader {
	mut l := &ClassLoader{
		cache:    map[string][]u8{}
		jars:     map[string]&JarFile{}
		jar_data: map[string][]u8{}
	}
	for p in paths {
		if os.is_dir(p) {
			l.entries << LoaderEntry{ kind: .directory, path: p }
		} else if os.is_file(p) && (p.ends_with('.jar') || p.ends_with('.zip')) {
			l.entries << LoaderEntry{ kind: .jar, path: p }
		} else if os.is_file(p) {
			l.entries << LoaderEntry{ kind: .directory, path: os.dir(p) }
		} else {
			return VmError{ kind: .io, message: 'class path entry does not exist: ${p}', offset: -1 }
		}
	}
	return l
}

// add_bytes registers in-memory class-file bytes.
pub fn (mut l ClassLoader) add_bytes(name string, data []u8) {
	l.entries << LoaderEntry{ kind: .bytes, name: name, data: data.clone() }
}

// add_jar_bytes registers a JAR from raw bytes (zip-in-zip plugin loading:
// the outer plugin archive is extracted in memory and its lib/*.jar entries
// are registered here under a synthetic name).
pub fn (mut l ClassLoader) add_jar_bytes(name string, data []u8) {
	jf := read_jar(data) or { return }
	l.jar_data[name] = data
	l.jars[name] = jf
	l.entries << LoaderEntry{ kind: .jar_bytes, path: name }
}

// resource_bytes looks up a resource by slash-separated path, delegating to
// the parent loader first (java.lang.ClassLoader getResource semantics).
pub fn (mut l ClassLoader) resource_bytes(path string) ![]u8 {
	if p := l.parent {
		if data := p.resource_bytes(path) {
			return data
		}
	}
	for e in l.entries {
		match e.kind {
			.bytes {
				if e.name == path {
					return e.data.clone()
				}
			}
			.jar, .jar_bytes {
				jf := l.jar_for(e.path)!
				if e2 := jf.entries[path] {
					if !e2.is_dir {
						return jf.entry_bytes(l.jar_data[e.path], path)!
					}
				}
			}
			.directory {
				p := os.join_path(e.path, path)
				if os.is_file(p) {
					return os.read_bytes(p) or {
						return VmError{ kind: .io, message: 'cannot read ${p}: ${err}', offset: -1 }
					}
				}
			}
		}
	}
	return VmError{ kind: .linkage, message: 'resource not found: ${path}', offset: -1 }
}

// add_jar registers a JAR file entry.
pub fn (mut l ClassLoader) add_jar(path string) ! {
	data := os.read_bytes(path) or {
		return VmError{ kind: .io, message: 'cannot read jar ${path}: ${err}', offset: -1 }
	}
	jf := read_jar(data)!
	l.jar_data[path] = data
	l.jars[path] = jf
	l.entries << LoaderEntry{ kind: .jar, path: path }
}

fn class_file_name(name string) string { return name.replace('.', '/') + '.class' }

// load_bytes returns the class-file bytes for `name`, resolving entries in
// registration order and delegating to the parent when nothing matches.
pub fn (mut l ClassLoader) load_bytes(name string) ![]u8 {
	if data := l.cache[name] {
		return data.clone()
	}
	fname := class_file_name(name)
	for e in l.entries {
		match e.kind {
			.bytes {
				if e.name == name {
					l.cache[name] = e.data.clone()
					return e.data.clone()
				}
			}
			.directory {
				p := os.join_path(e.path, fname)
				if os.is_file(p) {
					data := os.read_bytes(p) or {
						return VmError{ kind: .io, message: 'cannot read ${p}: ${err}', offset: -1 }
					}
					l.cache[name] = data
					return data.clone()
				}
			}
			.jar, .jar_bytes {
				jf := l.jar_for(e.path)!
				if e2 := jf.entries[fname] {
					if !e2.is_dir {
						data := jf.entry_bytes(l.jar_data[e.path], fname)!
						l.cache[name] = data
						return data.clone()
					}
				}
			}
		}
	}
	if l.parent != none {
		mut p := l.parent or { return VmError{ kind: .linkage, message: 'invalid parent loader', offset: -1 } }
		return p.load_bytes(name)
	}
	return VmError{ kind: .linkage, message: 'class not found: ${name}', offset: -1 }
}

fn (mut l ClassLoader) jar_for(path string) !&JarFile {
	if jf := l.jars[path] {
		return jf
	}
	l.add_jar(path)!
	return l.jars[path]!
}

// resource_on_loader resolves a resource through a java ClassLoader
// instance's loader (loader_ref.id != 0) or the platform loader (0),
// honoring the V-side parent chain.
pub fn (mut vm Vm) resource_on_loader(loader_ref ObjectRef, path string) ![]u8 {
	if loader_ref.id != 0 {
		if mut l := vm.loader_for(loader_ref.id) {
			if data := l.resource_bytes(path) {
				return data
			}
		}
	}
	return vm.inner.loader.resource_bytes(path)
}

// platform_cl_ref returns (creating on first use) the java ClassLoader
// instance standing in for the platform/app classpath loader.
pub fn (mut vm Vm) platform_cl_ref() !ObjectRef {
	vm.inner.juc_sync.lock()
	if vm.inner.platform_cl.id != 0 {
		p := vm.inner.platform_cl
		vm.inner.juc_sync.unlock()
		return p
	}
	vm.inner.juc_sync.unlock()
	ref := vm.alloc_instance('java/lang/ClassLoader', 0) or { return ObjectRef{ id: 0 } }
	mut paths := []JavaValue{}
	for p in vm.inner.config.class_path {
		sv := vm.new_java_string(string_to_units(p)) or { continue }
		paths << sv
	}
	arr := vm.alloc_array(.reference, 'Ljava/lang/String;', paths.len) or { return ObjectRef{ id: 0 } }
	mut ao := vm.heap(arr) or { return ObjectRef{ id: 0 } }
	for i, v in paths {
		ao.arr[i] = v
	}
	vm.loader_init(ref, reference_value(arr), null_value()) or { return ObjectRef{ id: 0 } }
	vm.inner.juc_sync.lock()
	if vm.inner.platform_cl.id == 0 {
		vm.inner.platform_cl = ref
	}
	p := vm.inner.platform_cl
	vm.inner.juc_sync.unlock()
	return p
}
