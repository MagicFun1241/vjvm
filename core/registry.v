module core

// Declarative registration API for synthesized JDK classes. One
// register_jdk_class call per Java class records its shape (super, interfaces,
// fields), its native method implementations and its static prefill —
// replacing the separate spec table / native registry / init-hook mechanisms.

pub struct JdkField {
pub:
	name      string
	desc      string
	is_static bool
}

pub struct JdkMethod {
pub:
	name string
	desc string
	f    NativeFn @[required]
}

pub struct JdkClass {
pub mut:
	name     string
	super_c  string // '' only for java/lang/Object itself
	ifaces   []string
	is_iface bool
	fields   []JdkField
	statics  map[string]JavaValue // pure-value static prefill, applied at class init
	init     ?InitHook            // hook for statics that allocate (System.out, Locale.ROOT, ...)
	methods  []JdkMethod
}

pub fn jdk_iface(name string, ifaces []string) JdkClass {
	return JdkClass{ name: name, ifaces: ifaces, is_iface: true }
}

pub fn jdk_class(name string, super_c string) JdkClass {
	return JdkClass{ name: name, super_c: super_c }
}

pub fn jdk_method(name string, desc string, f NativeFn) JdkMethod {
	return JdkMethod{ name: name, desc: desc, f: f }
}

pub fn jdk_field(name string, desc string) JdkField {
	return JdkField{ name: name, desc: desc }
}

pub fn jdk_static_field(name string, desc string) JdkField {
	return JdkField{ name: name, desc: desc, is_static: true }
}

// register_jdk_class records a synthesized class and its natives. Classes
// build lazily at first resolution; `statics` and `init` apply at class
// initialization (link.v runs init_hooks from ensure_initialized).
pub fn (mut vm Vm) register_jdk_class(c JdkClass) {
	if existing := vm.inner.synth_by_name[c.name] {
		// re-registration: keep the first shape/statics, merge extra methods
		for m in c.methods {
			vm.register_native(c.name, m.name, m.desc, m.f)
		}
		mut merged := existing
		merged.methods << c.methods
		vm.inner.synth_by_name[c.name] = merged
		return
	}
	vm.inner.synth_by_name[c.name] = c
	for m in c.methods {
		vm.register_native(c.name, m.name, m.desc, m.f)
	}
	if c.statics.len > 0 {
		statics := c.statics
		vm.inner.init_hooks[c.name] = fn [statics] (mut vm Vm, mut rc &RuntimeClass) ! {
			for name, v in statics {
				vm.set_static_slot_rc(mut rc, name, v)!
			}
		}
	}
	if hook := c.init {
		vm.inner.init_hooks[c.name] = hook
	}
}
