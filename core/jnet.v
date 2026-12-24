module core

import net
import sync

// Minimal TCP bridge over vlib/net for java.net.ServerSocket/Socket.
// Listeners and connections live in side tables keyed by heap-object id;
// both store `&net.TcpConn` (a listener's lsock field is unused).
// Reads go through an 8KB read-ahead buffer so byte-at-a-time InputStream
// reads cost no syscall per byte. Stream-view objects cache their &JNHandle
// directly (stream_handles) so the hot read/write path is lock-free.

@[heap]
pub struct JNHandle {
pub mut:
	lsock ?&net.TcpListener
	conn  ?&net.TcpConn
	rbuf  []u8
	rpos  int
	eof   bool
}

// StreamBinding pairs a stream-view object with its socket's handle and the
// socket object itself — populated once at getInputStream/getOutputStream,
// so the per-byte read path touches no lock.
@[heap]
pub struct StreamBinding {
pub:
	h    &JNHandle
	sock ObjectRef
}

fn jnet_lock(mut vm Vm) {
	vm.inner.juc_sync.lock()
}

fn jnet_unlock(mut vm Vm) {
	vm.inner.juc_sync.unlock()
}

// jnet_put registers a handle under a heap-object id and returns it.
pub fn (mut vm Vm) jnet_put(r ObjectRef, h &JNHandle) &JNHandle {
	jnet_lock(mut vm)
	vm.inner.jnet_handles[r.id] = h
	jnet_unlock(mut vm)
	return h
}

// jnet_get returns the handle for an object (or none).
pub fn (mut vm Vm) jnet_get(r ObjectRef) ?&JNHandle {
	jnet_lock(mut vm)
	defer {
		jnet_unlock(mut vm)
	}
	if h := vm.inner.jnet_handles[r.id] {
		return h
	}
	return none
}

// jnet_take removes and returns the handle (close path).
pub fn (mut vm Vm) jnet_take(r ObjectRef) ?&JNHandle {
	jnet_lock(mut vm)
	defer {
		jnet_unlock(mut vm)
	}
	mut h := ?&JNHandle(none)
	if found := vm.inner.jnet_handles[r.id] {
		h = found
	}
	vm.inner.jnet_handles.delete(r.id)
	return h
}

// jnet_bind_stream caches the socket's handle + socket ref under a stream
// view's id (RwMutex-guarded; hot path takes only a read lock).
pub fn (mut vm Vm) jnet_bind_stream(stream_ref ObjectRef, sock_ref ObjectRef, h &JNHandle) {
	vm.inner.jnet_stream_sync.lock()
	vm.inner.stream_handles[stream_ref.id] = &StreamBinding{ h: h, sock: sock_ref }
	vm.inner.jnet_stream_sync.unlock()
}

// jnet_stream_binding returns the cached binding for a stream view.
pub fn (mut vm Vm) jnet_stream_binding(stream_ref ObjectRef) ?&StreamBinding {
	vm.inner.jnet_stream_sync.rlock()
	defer {
		vm.inner.jnet_stream_sync.runlock()
	}
	if b := vm.inner.stream_handles[stream_ref.id] {
		return b
	}
	return none
}

// jnet_listen binds a TCP listener on host:port.
pub fn (mut vm Vm) jnet_listen(r ObjectRef, host string, port int) ! {
	l := net.listen_tcp(.ip, '${host}:${port}', net.ListenOptions{
		backlog: 128
	}) or {
		return VmError{ kind: .io, message: 'listen failed on ${host}:${port}: ${err}', offset: -1 }
	}
	vm.jnet_put(r, &JNHandle{ lsock: l })
}

// jnet_accept blocks accepting one connection and stores it under the
// returned fresh socket object.
pub fn (mut vm Vm) jnet_accept(r ObjectRef) !ObjectRef {
	mut hh := ?&JNHandle(none)
	if found := vm.jnet_get(r) {
		hh = found
	}
	h := hh or {
		return VmError{ kind: .io, message: 'socket closed', offset: -1 }
	}
	l := h.lsock or {
		return VmError{ kind: .io, message: 'not a listener', offset: -1 }
	}
	conn := l.accept() or {
		return VmError{ kind: .io, message: 'accept failed: ${err}', offset: -1 }
	}
	sref := vm.alloc_instance('java/net/Socket', 0) or { return err }
	vm.jnet_put(sref, &JNHandle{ conn: conn })
	return sref
}

// jnet_connect dials host:port and stores the connection under the socket
// object.
pub fn (mut vm Vm) jnet_connect(r ObjectRef, host string, port int) ! {
	conn := net.dial_tcp('${host}:${port}') or {
		return VmError{ kind: .io, message: 'connect failed to ${host}:${port}: ${err}', offset: -1 }
	}
	vm.jnet_put(r, &JNHandle{ conn: conn })
}

// jnet_handle_for returns the connection-bearing handle for a socket or a
// bound stream view (stream views win — they carry the same handle).
fn jnet_handle_for(mut vm Vm, r ObjectRef) !&JNHandle {
	if b := vm.jnet_stream_binding(r) {
		return b.h
	}
	if h := vm.jnet_get(r) {
		return h
	}
	return VmError{ kind: .io, message: 'socket closed', offset: -1 }
}

// jnet_fill reads up to 8KB from the socket into h.rbuf; false = EOF.
fn jnet_fill(mut vm Vm, mut h &JNHandle) !bool {
	if h.eof {
		return false
	}
	mut conn := h.conn or {
		return VmError{ kind: .io, message: 'not connected', offset: -1 }
	}
	mut tmp := []u8{len: 8192}
	n := conn.read(mut tmp) or {
		return VmError{ kind: .io, message: 'read failed: ${err}', offset: -1 }
	}
	if n <= 0 {
		h.eof = true
		return false
	}
	h.rbuf << tmp[..n]
	return true
}

// jnet_read_byte serves one byte from the read-ahead buffer.
pub fn (mut vm Vm) jnet_read_byte(r ObjectRef) !int {
	mut h := jnet_handle_for(mut vm, r)!
	if h.rpos >= h.rbuf.len {
		h.rbuf = []u8{}
		h.rpos = 0
		if !jnet_fill(mut vm, mut h)! {
			return -1
		}
	}
	v := h.rbuf[h.rpos]
	h.rpos++
	return int(v)
}

// jnet_read_bulk reads up to buf.len bytes; returns count read, -1 = EOF.
// Blocking contract: waits for at least one byte, may return fewer.
pub fn (mut vm Vm) jnet_read_bulk(r ObjectRef, mut buf []u8) !int {
	mut h := jnet_handle_for(mut vm, r)!
	mut n := 0
	// drain buffered bytes first
	for n < buf.len && h.rpos < h.rbuf.len {
		buf[n] = h.rbuf[h.rpos]
		h.rpos++
		n++
	}
	if n > 0 {
		return n
	}
	if h.rpos >= h.rbuf.len {
		h.rbuf = []u8{}
		h.rpos = 0
	}
	if h.eof {
		return -1
	}
	// nothing buffered: block for at least one byte straight into buf
	mut conn := h.conn or {
		return VmError{ kind: .io, message: 'not connected', offset: -1 }
	}
	got := conn.read(mut buf) or {
		return VmError{ kind: .io, message: 'read failed: ${err}', offset: -1 }
	}
	if got <= 0 {
		h.eof = true
		return -1
	}
	return got
}

// jnet_available returns buffered-byte count.
pub fn (mut vm Vm) jnet_available(r ObjectRef) !int {
	mut h := jnet_handle_for(mut vm, r)!
	return h.rbuf.len - h.rpos
}

// jnet_write writes raw bytes through the object's connection.
pub fn (mut vm Vm) jnet_write(r ObjectRef, data []u8) ! {
	mut h := jnet_handle_for(mut vm, r)!
	mut conn := h.conn or {
		return VmError{ kind: .io, message: 'not connected', offset: -1 }
	}
	conn.write(data) or {
		return VmError{ kind: .io, message: 'write failed: ${err}', offset: -1 }
	}
}

// jnet_close closes and deregisters the object's listener/connection.
pub fn (mut vm Vm) jnet_close(r ObjectRef) ! {
	h := vm.jnet_take(r) or { return }
	if mut l := h.lsock {
		l.close() or {}
	}
	if mut c := h.conn {
		c.close() or {}
	}
}
