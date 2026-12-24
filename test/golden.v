// Golden test runner: compiles test/java/*.java with javac (if available),
// runs each class with vjvm and with java, and compares outputs.
// Usage: v run test/golden.v
import os

const golden_classes = [
	'Hello',
	'Mini',
	'Arith',
	'Exc',
	'T2',
	'Oop',
	'Recipe',
	'Coll',
	'Lam',
	'RecMain',
	'Static',
	'ThrMin',
	'Thr',
	'Probe',
	'At',
	'Reg',
	'Refl',
	'Ann',
	'Strm',
	'Str2',
	'EnumT',
	'Refl2',
	'Juc',
	'JucThr',
	'ProxyA',
	'JucCf',
	'JucFt',
	'JucQ',
	'JucEx',
	'JucSync',
	'JucColl',
	'JucFj',
	'JRes',
	'JCharset',
]

struct RunOut {
	out string
	ex  int
}

fn runvjvm(cli string, class_name string) RunOut {
	r := os.execute('${cli} -cp test/classes ${class_name}')
	return RunOut{ out: r.output.replace('\r\n', '\n'), ex: r.exit_code }
}

fn runjava(class_name string) RunOut {
	r := os.execute('java -cp test/classes ${class_name}')
	return RunOut{ out: r.output.replace('\r\n', '\n'), ex: r.exit_code }
}

fn main() {
	javac := os.execute('javac -version')
	if javac.exit_code != 0 {
		eprintln('javac not found — skipping golden tests')
		exit(0)
	}
	// cmd.exe does not expand globs — enumerate the sources explicitly
	mut srcs := []string{}
	for f in os.walk_ext('test/java', '.java') {
		srcs << os.quoted_path(f)
	}
	compile := os.execute('javac -d test/classes ${srcs.join(' ')}')
	if compile.exit_code != 0 {
		eprintln('javac failed: ${compile.output}')
		exit(1)
	}
	// build the CLI once (module lookup: vjvm resolves as <VMODULES>/vjvm)
	os.setenv('VMODULES', os.dir(os.getwd()), true)
	cli := '${os.getwd()}${os.path_separator}test${os.path_separator}vjvm_cli.exe'
	bld := os.execute('v build -o "${cli}" cmd/vjvm/main.v')
	if bld.exit_code != 0 {
		eprintln('CLI build failed: ${bld.output}')
		exit(1)
	}
	mut fails := 0
	for c in golden_classes {
		v := runvjvm(cli, c)
		j := runjava(c)
		if v.out.trim_space() == j.out.trim_space() && v.ex == j.ex {
			println('OK   ${c}')
		} else {
			fails++
			println('FAIL ${c}')
			println('  vjvm exit=${v.ex}: ${v.out.trim_space()}')
			println('  java exit=${j.ex}: ${j.out.trim_space()}')
		}
	}
	if fails > 0 {
		eprintln('${fails} golden test(s) failed')
		exit(1)
	}
	println('all ${golden_classes.len} golden tests passed')
}
