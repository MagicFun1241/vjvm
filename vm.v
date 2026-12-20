module vjvm

import vjvm.core
import vjvm.jdk

// Public API surface. Vm is the embeddable runtime; the engine lives in the
// core submodule and the JDK builtins register from the jdk submodule.

// new_vm builds a Vm: loads the classpath, registers the JDK builtins, creates
// the main thread state.
pub fn new_vm(config VmConfig) !&Vm {
	mut vm := core.new_vm_state(config)!
	jdk.register_builtins(mut vm)!
	core.bootstrap(mut vm)!
	return vm
}
