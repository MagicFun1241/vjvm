module core

import net
import sync

// re-declared here because net.TcpSocket.set_option is module-private
fn C.setsockopt(sockfd i32, level i32, optname i32, optval voidptr, optlen u32) i32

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
	wbuf  []u8
	wlen  int
	wmu   sync.Mutex
}

const write_buf_cap = 16384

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
	mut conn := l.accept_only() or {
		return VmError{ kind: .io, message: 'accept failed: ${err}', offset: -1 }
	}
	// raw socket skips set_sock's set_dualstack/getsockname/reuse_addr
	// syscalls; NODELAY is re-set explicitly because vlib normally enables
	// it inside set_default_options, which the raw path skips
	conn.sock = net.tcp_socket_from_handle_raw(conn.handle)
	mut one := 1
	C.setsockopt(conn.handle, C.IPPROTO_TCP, C.TCP_NODELAY, voidptr(&one), u32(sizeof(int)))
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

// jnet_handle_for_ts is the hot-path variant: a per-thread single-entry memo
// skips the RwMutex-protected binding lookup for repeated reads/writes on
// the same stream object.
fn jnet_handle_for_ts(mut vm Vm, r ObjectRef, mut ts &ThreadState) !&JNHandle {
	if ts.sj_id == r.id {
		if h := ts.sj_h {
			return h
		}
	}
	h := jnet_handle_for(mut vm, r)!
	ts.sj_id = r.id
	ts.sj_h = h
	return h
}

// jnet_fill reads up to 8KB from the socket into h.rbuf; false = EOF.
// Flushes pending writes first — the peer must see our response before we
// block waiting for its next request.
fn jnet_fill(mut h &JNHandle) !bool {
	if h.eof {
		return false
	}
	mut conn := h.conn or {
		return VmError{ kind: .io, message: 'not connected', offset: -1 }
	}
	// flush under the write lock, but never hold it across the blocking read
	h.wmu.lock()
	jnet_flush_handle(mut h) or {
		h.wmu.unlock()
		return err
	}
	h.wmu.unlock()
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
	return jnet_read_byte_h(mut h)
}

// jnet_read_byte_ts is the hot-path variant with the per-thread handle memo.
pub fn (mut vm Vm) jnet_read_byte_ts(r ObjectRef, mut ts &ThreadState) !int {
	mut h := jnet_handle_for_ts(mut vm, r, mut ts)!
	return jnet_read_byte_h(mut h)
}

fn jnet_read_byte_h(mut h &JNHandle) !int {
	if h.rpos >= h.rbuf.len {
		h.rbuf = []u8{}
		h.rpos = 0
		if !jnet_fill(mut h)! {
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
	// nothing buffered: flush pending writes (never holding the lock across
	// the blocking read), then block for at least one byte straight into buf
	mut conn := h.conn or {
		return VmError{ kind: .io, message: 'not connected', offset: -1 }
	}
	h.wmu.lock()
	jnet_flush_handle(mut h) or {
		h.wmu.unlock()
		return err
	}
	h.wmu.unlock()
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

// jnet_flush_handle pushes pending write-buffer bytes to the wire. Callers
// hold h.wmu.
fn jnet_flush_handle(mut h &JNHandle) ! {
	if h.wlen == 0 {
		return
	}
	mut conn := h.conn or {
		return VmError{ kind: .io, message: 'not connected', offset: -1 }
	}
	conn.write(h.wbuf[..h.wlen]) or {
		return VmError{ kind: .io, message: 'write failed: ${err}', offset: -1 }
	}
	h.wlen = 0
}

// jnet_force_flush pushes any buffered bytes for an object's socket.
pub fn (mut vm Vm) jnet_force_flush(r ObjectRef) ! {
	mut h := jnet_handle_for(mut vm, r)!
	jnet_force_flush_h(mut h)!
}

pub fn (mut vm Vm) jnet_force_flush_ts(r ObjectRef, mut ts &ThreadState) ! {
	mut h := jnet_handle_for_ts(mut vm, r, mut ts)!
	jnet_force_flush_h(mut h)!
}

fn jnet_force_flush_h(mut h &JNHandle) ! {
	h.wmu.lock()
	defer {
		h.wmu.unlock()
	}
	jnet_flush_handle(mut h)!
}

// jnet_write buffers bytes on the object's socket, coalescing small writes
// into one send. Payloads at least half the buffer bypass it.
pub fn (mut vm Vm) jnet_write(r ObjectRef, data []u8) ! {
	if data.len == 0 {
		return
	}
	mut h := jnet_handle_for(mut vm, r)!
	jnet_write_h(mut h, data)!
}

pub fn (mut vm Vm) jnet_write_ts(r ObjectRef, data []u8, mut ts &ThreadState) ! {
	if data.len == 0 {
		return
	}
	mut h := jnet_handle_for_ts(mut vm, r, mut ts)!
	jnet_write_h(mut h, data)!
}

fn jnet_write_h(mut h &JNHandle, data []u8) ! {
	h.wmu.lock()
	defer {
		h.wmu.unlock()
	}
	if data.len >= write_buf_cap / 2 {
		jnet_flush_handle(mut h)!
		mut conn := h.conn or {
			return VmError{ kind: .io, message: 'not connected', offset: -1 }
		}
		conn.write(data) or {
			return VmError{ kind: .io, message: 'write failed: ${err}', offset: -1 }
		}
		return
	}
	if h.wbuf.len == 0 {
		h.wbuf = []u8{len: write_buf_cap}
	}
	if h.wlen + data.len > write_buf_cap {
		jnet_flush_handle(mut h)!
	}
	copy(mut h.wbuf[h.wlen..], data)
	h.wlen += data.len
}

// jnet_write_slots appends Java byte-array slots straight into the socket's
// write buffer — no temp []u8. src has off..off+ln in range.
pub fn (mut vm Vm) jnet_write_slots(r ObjectRef, src []JavaValue, off int, ln int) ! {
	if ln <= 0 {
		return
	}
	mut h := jnet_handle_for(mut vm, r)!
	jnet_write_slots_h(mut h, src, off, ln)!
}

pub fn (mut vm Vm) jnet_write_slots_ts(r ObjectRef, src []JavaValue, off int, ln int, mut ts &ThreadState) ! {
	if ln <= 0 {
		return
	}
	mut h := jnet_handle_for_ts(mut vm, r, mut ts)!
	jnet_write_slots_h(mut h, src, off, ln)!
}

fn jnet_write_slots_h(mut h &JNHandle, src []JavaValue, off int, ln int) ! {
	h.wmu.lock()
	defer {
		h.wmu.unlock()
	}
	if ln >= write_buf_cap / 2 {
		jnet_flush_handle(mut h)!
		mut conn := h.conn or {
			return VmError{ kind: .io, message: 'not connected', offset: -1 }
		}
		mut tmp := []u8{len: ln}
		for i := 0; i < ln; i++ {
			tmp[i] = u8(src[off + i].i & 0xFF)
		}
		conn.write(tmp) or {
			return VmError{ kind: .io, message: 'write failed: ${err}', offset: -1 }
		}
		return
	}
	if h.wbuf.len == 0 {
		h.wbuf = []u8{len: write_buf_cap}
	}
	if h.wlen + ln > write_buf_cap {
		jnet_flush_handle(mut h)!
	}
	for i := 0; i < ln; i++ {
		h.wbuf[h.wlen + i] = u8(src[off + i].i & 0xFF)
	}
	h.wlen += ln
}

// jnet_close flushes pending writes, then closes and deregisters the
// object's listener/connection.
pub fn (mut vm Vm) jnet_close(r ObjectRef) ! {
	mut hh := ?&JNHandle(none)
	if found := vm.jnet_take(r) {
		hh = found
	}
	mut h := hh or { return }
	h.wmu.lock()
	jnet_flush_handle(mut h) or {}
	h.wmu.unlock()
	if mut l := h.lsock {
		l.close() or {}
	}
	if mut c := h.conn {
		c.close() or {}
	}
}
