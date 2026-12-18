// Performance baseline harness: builds the CLI (-prod), runs Bench.java's
// fixed workload under vjvm N times, reports best/median wall time.
// Usage: v run test/bench.v [iterations]
import os
import time

fn main() {
	runs := if os.args.len > 1 { os.args[1].int() } else { 5 }
	os.setenv('VMODULES', os.dir(os.getwd()), true)
	cli := '${os.getwd()}${os.path_separator}test${os.path_separator}vjvm_bench.exe'
	bld := os.execute('v -prod -o "${cli}" cmd/vjvm/main.v')
	if bld.exit_code != 0 {
		eprintln('build failed: ${bld.output}')
		exit(1)
	}
	// compile the bench class
	compile := os.execute('javac -d test/classes test/java/Bench.java')
	if compile.exit_code != 0 {
		eprintln('javac failed: ${compile.output}')
		exit(1)
	}
	mut times := []i64{}
	for i := 0; i < runs; i++ {
		sw := time.new_stopwatch()
		r := os.execute('"${cli}" -cp test/classes Bench')
		elapsed := sw.elapsed().milliseconds()
		if r.exit_code != 0 {
			eprintln('run failed: ${r.output}')
			exit(1)
		}
		times << elapsed
		println('run ${i + 1}: ${elapsed} ms   ${r.output.trim_space()}')
	}
	times.sort()
	best := times[0]
	med := times[times.len / 2]
	println('best=${best} ms  median=${med} ms  runs=${runs}')
}
