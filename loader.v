module vjvm

import os

pub enum LoaderEntryKind {
	directory
	jar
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
			.jar {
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
