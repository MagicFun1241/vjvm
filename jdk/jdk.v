module jdk

import vjvm.core

// JDK builtin areas. Every shape and native registration is lazy — classes
// materialize at first resolution, natives fill the registry at startup.
pub fn register_builtins(mut vm core.Vm) ! {
	register_lang(mut vm)
	register_string(mut vm)
	register_math(mut vm)
	register_wrapper(mut vm)!
	register_io(mut vm)
	register_thread(mut vm)!
	register_collections(mut vm)!
	register_concurrent(mut vm)!
	register_proxy(mut vm)
	register_classloader(mut vm)
	register_io2(mut vm)!
	register_charset(mut vm)!
	register_net_url(mut vm)
	register_net_sockets(mut vm)!
	register_juc_queues(mut vm)!
	register_juc_executors(mut vm)!
	register_juc_synchronizers(mut vm)!
	register_juc_misc(mut vm)!
	register_forkjoin(mut vm)!
	register_regex(mut vm)
	register_reflect(mut vm)
	register_anno(mut vm)
	register_stream(mut vm)
}
