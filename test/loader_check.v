// Per-loader namespace test (M4). Run from the repo root:
//   VMODULES=<repo parent> v run test/loader_test.v
// Compiles two same-named Foo classes into separate directories, loads them
// through two java.lang.ClassLoader instances on a per-loader-namespaces VM,
// and asserts isolation + parent sharing.
import os
import vjvm
import vjvm.core

fn main() {
	mut fails := 0
	// compile the loader fixtures
	os.mkdir_all('test/loaderlib_a') or {}
	os.mkdir_all('test/loaderlib_b') or {}
	a := os.execute('javac -d test/loaderlib_a test/loadersrc/a/Foo.java')
	if a.exit_code != 0 {
		eprintln('javac A failed: ${a.output}')
		exit(1)
	}
	b := os.execute('javac -d test/loaderlib_b test/loadersrc/b/Foo.java')
	if b.exit_code != 0 {
		eprintln('javac B failed: ${b.output}')
		exit(1)
	}
	shr := os.execute('javac -d test/classes test/java/Shr.java')
	if shr.exit_code != 0 {
		eprintln('javac Shr failed: ${shr.output}')
		exit(1)
	}

	mut cfg := vjvm.VmConfig{
		class_path:            ['test/classes']
		per_loader_namespaces: true
	}
	vm := vjvm.new_vm(cfg) or {
		eprintln('vm init failed: ${err}')
		exit(1)
	}
	mut ts := vm.inner.main_thread

	mk_paths := fn (vm &vjvm.Vm, dir string) !core.JavaValue {
		arr := vm.alloc_array(.reference, 'Ljava/lang/String;', 1)!
		mut ao := vm.heap(arr)!
		ao.arr[0] = vm.new_java_string(core.string_to_units(dir))!
		return core.reference_value(arr)
	}

	// two loader instances over the two Foo directories
	pa := mk_paths(vm, 'test/loaderlib_a')!
	pb := mk_paths(vm, 'test/loaderlib_b')!
	l1 := vm.alloc_instance('java/lang/ClassLoader', 0)!
	l2 := vm.alloc_instance('java/lang/ClassLoader', 0)!
	vm.invoke('java/lang/ClassLoader', '<init>', '([Ljava/lang/String;)V', [
		core.reference_value(l1),
		pa,
	])!
	vm.invoke('java/lang/ClassLoader', '<init>', '([Ljava/lang/String;)V', [
		core.reference_value(l2),
		pb,
	])!

	n1 := vm.new_java_string(core.string_to_units('Foo'))!
	m1 := vm.invoke('java/lang/ClassLoader', 'loadClass', '(Ljava/lang/String;)Ljava/lang/Class;', [
		core.reference_value(l1),
		n1,
	])!
	m2 := vm.invoke('java/lang/ClassLoader', 'loadClass', '(Ljava/lang/String;)Ljava/lang/Class;', [
		core.reference_value(l2),
		n1,
	])!

	rc1 := vm.resolve_class_for(l1.id, 'Foo')!
	rc2 := vm.resolve_class_for(l2.id, 'Foo')!

	// 1. distinct classes: same name, different defining loaders
	if rc1.mirror.id == rc2.mirror.id {
		fails++
		println('FAIL loaders share the Foo class (namespaces not isolated)')
	}
	// static tag differs: A vs B
	v1 := vm.call_target(vm.resolve_static_method(rc1, 'tag', '()Ljava/lang/String;')!, core.null_ref, [], mut ts)!
	v2 := vm.call_target(vm.resolve_static_method(rc2, 'tag', '()Ljava/lang/String;')!, core.null_ref, [], mut ts)!
	if vm.string_of(v1)! != 'A' || vm.string_of(v2)! != 'B' {
		fails++
		println('FAIL tags: ${vm.string_of(v1)!} / ${vm.string_of(v2)!}')
	}
	// defining loaders stamped
	if rc1.defining_loader == 0 || rc2.defining_loader == 0 || rc1.defining_loader == rc2.defining_loader {
		fails++
		println('FAIL defining_loader not stamped per loader')
	}

	// 2. parent sharing: Shr lives on the platform classpath; both loaders
	// must resolve to the SAME runtime class
	nsh := vm.new_java_string(core.string_to_units('Shr'))!
	msh1 := vm.invoke('java/lang/ClassLoader', 'loadClass', '(Ljava/lang/String;)Ljava/lang/Class;', [
		core.reference_value(l1),
		nsh,
	])!
	msh2 := vm.invoke('java/lang/ClassLoader', 'loadClass', '(Ljava/lang/String;)Ljava/lang/Class;', [
		core.reference_value(l2),
		nsh,
	])!
	if msh1.ref.id != msh2.ref.id {
		fails++
		println('FAIL platform class not shared across loaders')
	}

	// 3. getParent returns null (platform parent is implicit, not an instance)
	gp := vm.invoke('java/lang/ClassLoader', 'getParent', '()Ljava/lang/ClassLoader;', [
		core.reference_value(l1),
	])!
	if !core.is_null(gp) {
		fails++
		println('FAIL getParent should be null')
	}

	if fails == 0 {
		println('loader_test: all checks passed')
	} else {
		println('loader_test: ${fails} check(s) failed')
		exit(1)
	}
}
