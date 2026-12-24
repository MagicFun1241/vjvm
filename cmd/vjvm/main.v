module main

import vjvm
import os

fn main() {
	mut cp := '.'
	mut verify := true
	mut pool := true
	mut main_class := ''
	mut prog_args := []string{}
	rest := os.args[1..]
	mut i := 0
	for i < rest.len {
		a := rest[i]
		if a == '-cp' || a == '-classpath' {
			if i + 1 < rest.len {
				cp = rest[i + 1]
				i += 2
				continue
			}
		} else if a == '-no-verify' {
			verify = false
			i++
			continue
		} else if a == '-no-pool' {
			pool = false
			i++
			continue
		} else if a == '--' {
			main_class = rest[i + 1]
			prog_args = rest[i + 2..]
			break
		} else if !a.starts_with('-') {
			main_class = a
			prog_args = rest[i + 1..]
			break
		}
		i++
	}
	if main_class == '' {
		eprintln('usage: vjvm [-cp paths] [-no-verify] Main [args...]')
		exit(2)
	}
	mut cfg := vjvm.VmConfig{
		class_path:     cp.split(':')
		verify:         verify
		pooled_threads: pool
	}
	vm := vjvm.new_vm(cfg) or {
		eprintln('vjvm: ${err}')
		exit(1)
	}
	vm.invoke_main(main_class, prog_args) or {
		if err is vjvm.VmError {
			if err.kind == .exit {
				exit(err.exit_code)
			}
			if err.kind == .uncaught {
				if exc := err.exception {
					vm.print_exception(exc)
					exit(1)
				}
			}
		}
		eprintln('vjvm: ${err}')
		exit(1)
	}
}
