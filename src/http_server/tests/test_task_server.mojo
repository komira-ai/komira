# =============================================================================
# test_task_server.mojo — the HTTP server shape with one task per connection on
# the shared reactor
# =============================================================================
# Step 12 of docs/design/work_stealing_runtime.md, "Order of work". Each
# connection is an `HttpTask.connection` on `WorkStealingRuntime`, which reads,
# answers and writes through its socket's `Registration` of the shared reactor;
# the acceptor is an `HttpTask.acceptor` that finishes with its listener and
# the sockets it accepted, and the test spawns their connections, as a program
# does.
#
# Some tests run the tasks on a runtime; others run a task's steps by hand with
# a `StepIo` of their own, after the peer has written everything, so each step
# finds what it needs or parks with nothing to wake it. The peer is the other
# end of a Unix socket pair, or a TCP client on 127.0.0.1 with a port the kernel
# picks. No test reads a clock or sleeps: a test waits for the peer's bytes, the
# runtime's counters and words that a dispatch raises and waits on (a dispatch
# that waits holds its worker), each read again after a `cpu_pause`.
# =============================================================================

from std.builtin.swap import swap
from std.ffi import external_call
from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.os import chdir, remove
from std.os.path import exists
from std.pathlib import cwd
from std.testing import (
    assert_equal,
    assert_false,
    assert_not_equal,
    assert_true,
)

from atomic_alias import AtomicI32, AtomicI64
from containers.slab import Slab
from libc.owned_fd import OwnedFd
from libc.posix import _thread_self
from libc.unix_socket import unix_connect, unix_listen, unix_socketpair
from runtime_paths import test_tmpdir

from async_rt.reactor.socket_io import (
    try_io_connect,
    try_io_read,
    try_io_write,
)
from async_rt.reactor.socket_setup import (
    inet_loopback_be,
    set_nonblocking,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
)
from async_rt.runtime.tcp_stream import TcpListener
from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import SharedReactor
from async_rt.work_stealing.step_io import COOP_BUDGET, StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    TASK_STEP_DONE,
    TASK_STEP_PARKED,
    TASK_STEP_YIELDED,
)
from http_core.codec.h1.parser import build_error_response_bytes
from http_core.codec.types import HttpRequest, HttpResponse

from http_server.server_config import HttpServerConfig
from http_server.task_server import (
    ACCEPT_BATCH_MAX,
    HttpTask,
    HttpTaskEnd,
    TaskDispatcher,
    TaskListener,
)


# -----------------------------------------------------------------------------
# A board the dispatches write on, and the dispatcher.
# -----------------------------------------------------------------------------


comptime _V_DISPATCHED = 15  # the requests dispatched
comptime _BIG = 4 << 20  # the body of "/big": more than a socket buffer holds


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its integer storage, as
    # the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_value() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: as `_new_word`: a fresh allocation of one AtomicI64 that this
    # function alone holds, handed to the OwnedPointer, zeroed through its
    # integer storage.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: List[OwnedPointer[AtomicI32]]
    var values: List[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.words = List[OwnedPointer[AtomicI32]](capacity=8)
        for _ in range(8):
            self.words.append(_new_word())
        self.values = List[OwnedPointer[AtomicI64]](capacity=16)
        for _ in range(16):
            self.values.append(_new_value())


def _raise(mut board: ArcPointer[_Board], w: Int):
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _value(board: ArcPointer[_Board], v: Int) -> Int64:
    return board[].values[v][].load()


def _thread_id() -> Int64:
    """The calling thread's `pthread_self()`, as an identity only."""
    return Int64(_thread_self())


def _digit(path: String, i: Int) -> Int:
    return Int(path.as_bytes()[i]) - ord("0")


struct _Echo(TaskDispatcher):
    """Answers by path: "/e<s>" records the thread in value s; "/h<w1><w2><s>"
    raises word w1, waits until word w2 holds 1, then records the thread in
    value s; "/big" answers `_BIG` bytes; "/body" answers the request's body;
    "/none" answers 204 with no body; "/fail" raises. Every other answer has
    the path as its body."""

    var board: ArcPointer[_Board]

    def __init__(out self, board: ArcPointer[_Board]):
        self.board = ArcPointer[_Board](copy=board)

    def __init__(out self, *, copy: Self):
        self.board = ArcPointer[_Board](copy=copy.board)

    def dispatch(mut self, var req: HttpRequest) raises -> HttpResponse:
        _ = self.board[].values[_V_DISPATCHED][].fetch_add(Int64(1))
        var path = req.path
        var resp = HttpResponse(Int32(200))
        if path == "/fail":
            raise Error("the dispatcher failed")
        if path == "/none":
            return HttpResponse(Int32(204))
        if path == "/big":
            for i in range(_BIG):
                resp.body.append(UInt8(i % 251))
            return resp^
        if path == "/body":
            resp.body = req.body.copy()
            return resp^
        if path.startswith("/h"):
            _raise(self.board, _digit(path, 2))
            _wait_until(self.board, _digit(path, 3), Int32(1))
            self.board[].values[_digit(path, 4)][].store(_thread_id())
        elif path.startswith("/e"):
            self.board[].values[_digit(path, 2)][].store(_thread_id())
        resp.body = _bytes(path)
        return resp^


# -----------------------------------------------------------------------------
# Bytes and the peer.
# -----------------------------------------------------------------------------


def _bytes(s: String) -> List[UInt8]:
    var bs = s.as_bytes()
    var out = List[UInt8](capacity=len(bs))
    for i in range(len(bs)):
        out.append(bs[i])
    return out^


def _text(bytes: List[UInt8]) -> String:
    var s = String()
    for i in range(len(bytes)):
        s += chr(Int(bytes[i]))
    return s^


def _repeat(c: String, n: Int) -> String:
    var s = String()
    for _ in range(n):
        s += c
    return s^


def _get(path: String, extra: String = "") -> String:
    return "GET " + path + " HTTP/1.1\r\nhost: t\r\n" + extra + "\r\n"


def _ok(body: String, close: Bool = False) -> String:
    """The answer to an `_Echo` request whose body is `body`."""
    var head = String("HTTP/1.1 200 OK\r\n")
    if close:
        head += "connection: close\r\n"
    return head + "content-length: " + String(body.byte_length()) + "\r\n\r\n" + body


def _refused(status: UInt16) -> String:
    var out = List[UInt8]()
    build_error_response_bytes(status, out)
    return _text(out)


def _send(fd: Int32, text: String) raises:
    """Write all of `text` to `fd`, waiting while its buffer is full."""
    var bytes = _bytes(text)
    var sent = 0
    while sent < len(bytes):
        var r = try_io_write(fd, Span(bytes)[sent:])
        if r.is_would_block():
            cpu_pause()
            continue
        assert_true(r.is_ready(), "the peer's write must not fail")
        sent += Int(r.value())


def _recv(fd: Int32, count: Int) raises -> String:
    """Read exactly `count` bytes from `fd`, waiting until they come."""
    var out = List[UInt8](capacity=count)
    var buf = List[UInt8](length=65536, fill=UInt8(0))
    while len(out) < count:
        var want = min(count - len(out), len(buf))
        var r = try_io_read(fd, Span(buf)[:want])
        if r.is_would_block():
            cpu_pause()
            continue
        assert_true(
            r.is_ready() and r.value() > 0,
            "the answer was cut after " + String(len(out)) + " of "
            + String(count) + " bytes (read gave " + String(r.value())
            + ", error " + String(r.is_error()) + "): " + _text(out),
        )
        for i in range(Int(r.value())):
            out.append(buf[i])
    return _text(out)


def _recv_to_end(fd: Int32) raises -> String:
    """Read from `fd` until the task closes its end; the bytes as text."""
    return _text(_recv_bytes_to_end(fd))


def _recv_bytes_to_end(fd: Int32) raises -> List[UInt8]:
    """Read from `fd` until the task closes its end."""
    var out = List[UInt8]()
    var buf = List[UInt8](length=4096, fill=UInt8(0))
    while True:
        var r = try_io_read(fd, Span(buf))
        if r.is_would_block():
            cpu_pause()
            continue
        assert_true(r.is_ready(), "the read must not fail")
        if r.value() == 0:
            return out^
        for i in range(Int(r.value())):
            out.append(buf[i])


def _assert_big_answer(got: List[UInt8]) raises:
    """`got` is the whole answer to "/big" with `connection: close`, in
    order."""
    var head = String("HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: ")
    head += String(_BIG) + "\r\n\r\n"
    assert_equal(len(got), head.byte_length() + _BIG)
    var got_head = List[UInt8]()
    for i in range(head.byte_length()):
        got_head.append(got[i])
    assert_equal(_text(got_head), head)
    for i in range(_BIG):
        if Int(got[head.byte_length() + i]) != i % 251:
            assert_equal(Int(got[head.byte_length() + i]), i % 251, "body byte " + String(i))


def _connect(port: UInt16) raises -> OwnedFd:
    var fd = OwnedFd(socket_tcp_nonblocking())
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    var r = try_io_connect(fd.raw(), Span[UInt8](addr))
    assert_false(r.is_error(), "a loopback connect must not fail")
    return fd^


def _take(mut end: OwnedFd) -> OwnedFd:
    var fd = OwnedFd(Int32(-1))
    swap(fd, end)
    return fd^


def _status_flags(fd: Int32) raises -> Int32:
    """`fd`'s file status flags, `fcntl(fd, F_GETFL)`."""
    # FFI-BOUNDARY: `komira_fcntl_get_flags` is the C shim of async_rt's
    # reactor/_posix_shim.c, linked into every binary that links async_rt: a
    # fixed-arity `fcntl(fd, F_GETFL)` that takes F_GETFL from the system
    # header. It takes one int and returns an int, -1 when the flags cannot
    # be read. No pointer crosses; `fd` stays owned by the caller.
    var flags = external_call["komira_fcntl_get_flags", Int32](fd)
    assert_true(flags >= Int32(0), "fcntl(F_GETFL) must not fail")
    return flags


def _nonblock_bit() raises -> Int32:
    """The `O_NONBLOCK` bit of the system, read off a socket that
    `set_nonblocking` changes, so no number is written here."""
    var probe = unix_socketpair()
    var before = _status_flags(probe.first.raw())
    set_nonblocking(probe.first.raw())
    var bit = _status_flags(probe.first.raw()) & ~before
    _ = probe^  # the pair lives until its flags are read
    assert_not_equal(bit, Int32(0))
    return bit


def _drain_ready(fd: Int32, mut out: List[UInt8]) raises -> Int:
    """Append to `out` what the non-blocking `fd` holds now, until a read
    would block or the peer has closed; the bytes read."""
    var buf = List[UInt8](length=65536, fill=UInt8(0))
    var total = 0
    while True:
        var r = try_io_read(fd, Span(buf))
        if r.is_would_block():
            return total
        assert_true(r.is_ready(), "the read must not fail")
        if r.value() == 0:
            return total
        for i in range(Int(r.value())):
            out.append(buf[i])
        total += Int(r.value())


# -----------------------------------------------------------------------------
# Tasks.
# -----------------------------------------------------------------------------


comptime _Task = HttpTask[_Echo]


def _config() -> HttpServerConfig:
    return HttpServerConfig.default_ephemeral()


def _runtime(workers: Int) raises -> WorkStealingRuntime[_Task]:
    return WorkStealingRuntime[_Task](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=256,
            max_tasks=256,
            worker_threads=Optional[Int](workers),
        )
    )


def _join(var handle: WorkStealingJoinHandle[_Task]) raises -> HttpTaskEnd:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, outcome.message())
    return outcome.take_value()


def _run_by_hand(mut task: _Task) -> UInt8:
    """One step with a full budget and no task named: DONE, or PARKED with
    nothing to wake it."""
    var io = StepIo()
    while True:
        var kind = task.step(io).kind()
        if kind != TASK_STEP_YIELDED:
            return kind
        io = StepIo()


# -----------------------------------------------------------------------------
# On the runtime.
# -----------------------------------------------------------------------------


def test_each_accepted_connection_is_served_by_its_own_task() raises:
    """The acceptor parks until clients connect and finishes with its
    listener and their sockets; each socket becomes a connection task. Both
    connections are open at once, each answers its own client, and each
    task finishes, when its client closes, with the requests it answered."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2)
    var reactor = rt.reactor()
    var listener = TaskListener.bind(reactor, inet_loopback_be(), UInt16(0), Int32(16))
    var port = listener.local_port()
    var acceptor = rt.spawn(_Task.acceptor(listener^))
    while rt.metrics().parked_workers != 2:
        cpu_pause()
    assert_false(acceptor.is_finished())

    var c0 = _connect(port)
    var c1 = _connect(port)
    var conns = Slab[WorkStealingJoinHandle[_Task]].with_capacity(2)
    var end = _join(acceptor^)
    while True:
        assert_equal(end.accept_errno(), Int32(0))
        var fds = end.take_accepted()
        for i in range(len(fds)):
            conns.append(
                rt.spawn(_Task.connection(_take(fds[i]), reactor, _Echo(board), _config()))
            )
        if len(conns) == 2:
            break
        end = _join(rt.spawn(_Task.acceptor(end.take_listener())))
    var listener_again = end.take_listener()

    _send(c0.raw(), _get("/e0"))
    _send(c1.raw(), _get("/e1"))
    assert_equal(_recv(c0.raw(), _ok("/e0").byte_length()), _ok("/e0"))
    assert_equal(_recv(c1.raw(), _ok("/e1").byte_length()), _ok("/e1"))
    _ = c0^
    _ = c1^
    var second = _join(conns.take_at(1))
    var first = _join(conns.take_at(0))
    assert_equal(first.requests(), 1)
    assert_equal(second.requests(), 1)
    var message = String()
    try:
        _ = first.take_listener()
    except e:
        message = String(e)
    assert_equal(message, "HttpTaskEnd.take_listener: no listener")
    while rt.metrics().registrations != 1:  # the listener's
        cpu_pause()
    _ = listener_again^
    _ = rt^


def test_connection_resumes_on_another_worker_while_its_worker_is_held() raises:
    """A connection answers on worker B and parks on its read. B is then
    held in another connection's dispatch. The next request comes; the
    shared reactor wakes the task and worker A answers it."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2)
    var reactor = rt.reactor()
    var hold_a = unix_socketpair()
    var hold_b = unix_socketpair()
    var conn = unix_socketpair()

    # Hold worker A in a dispatch, so the connection starts on worker B.
    var ha = rt.spawn(_Task.connection(_take(hold_a.first), reactor, _Echo(board), _config()))
    _send(hold_a.second.raw(), _get("/h016"))
    _wait_until(board, 0, Int32(1))
    var task = rt.spawn(_Task.connection(_take(conn.first), reactor, _Echo(board), _config()))
    _send(conn.second.raw(), _get("/e0"))
    assert_equal(_recv(conn.second.raw(), _ok("/e0").byte_length()), _ok("/e0"))

    # Hold worker B, then free A; the next request can only run on A.
    var hb = rt.spawn(_Task.connection(_take(hold_b.first), reactor, _Echo(board), _config()))
    _send(hold_b.second.raw(), _get("/h237"))
    _wait_until(board, 2, Int32(1))
    _raise(board, 1)
    assert_equal(_recv(hold_a.second.raw(), _ok("/h016").byte_length()), _ok("/h016"))
    _send(conn.second.raw(), _get("/e1"))
    assert_equal(_recv(conn.second.raw(), _ok("/e1").byte_length()), _ok("/e1"))

    assert_not_equal(_value(board, 0), _value(board, 1))
    assert_equal(_value(board, 1), _value(board, 6))  # A answered "/e1"
    assert_equal(board[].words[3][].load(), Int32(0))  # B was held all along
    _raise(board, 3)
    assert_equal(_recv(hold_b.second.raw(), _ok("/h237").byte_length()), _ok("/h237"))
    _ = conn^
    _ = hold_a^
    _ = hold_b^
    assert_equal(_join(task^).requests(), 2)
    _ = _join(ha^)
    _ = _join(hb^)
    _ = rt^


def test_answer_larger_than_the_socket_buffer_parks_until_the_peer_reads() raises:
    """An answer larger than the socket's buffer fills it; the task parks on
    the write and its only worker parks too. As the peer reads, the shared
    reactor wakes the task, and the whole answer arrives in order."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(1)
    var reactor = rt.reactor()
    var pair = unix_socketpair()
    var task = rt.spawn(_Task.connection(_take(pair.first), reactor, _Echo(board), _config()))
    _send(pair.second.raw(), _get("/big", "connection: close\r\n"))
    while _value(board, _V_DISPATCHED) != 1 or rt.metrics().parked_workers != 1:
        cpu_pause()
    assert_false(task.is_finished())

    _assert_big_answer(_recv_bytes_to_end(pair.second.raw()))
    assert_equal(_join(task^).requests(), 1)
    _ = pair^
    _ = rt^


def test_acceptor_takes_at_most_a_batch_and_leaves_the_rest_queued() raises:
    """With more connections waiting than one batch, the acceptor finishes
    with ACCEPT_BATCH_MAX of them; the next acceptor takes the one left.
    The listener is a Unix socket, whose connect returns once the
    connection is queued, so every connection waits before the acceptor
    runs. The socket is a short name in the test's scratch directory,
    entered for the case, because an AF_UNIX address holds at most 107 path
    bytes on Linux and 103 on macOS and the scratch directory's own path can
    be longer; the case removes the file and goes back."""
    var rt = _runtime(1)
    var reactor = rt.reactor()
    var home = String(cwd())
    chdir(test_tmpdir())
    var path = String("task_server_batch.sock")
    var fd = unix_listen(path, backlog=ACCEPT_BATCH_MAX + 8)
    set_nonblocking(fd.raw())
    # The test keeps the listening socket; the listener only borrows it.
    var listener = TaskListener(
        TcpListener.from_listening_fd(fd.raw(), owns_fd=False), reactor
    )
    var clients = Slab[OwnedFd].with_capacity(ACCEPT_BATCH_MAX + 1)
    for _ in range(ACCEPT_BATCH_MAX + 1):
        clients.append(unix_connect(path))
    var first = _join(rt.spawn(_Task.acceptor(listener^)))
    assert_equal(first.accepted_count(), ACCEPT_BATCH_MAX)
    var second = _join(rt.spawn(_Task.acceptor(first.take_listener())))
    assert_equal(second.accepted_count(), 1)
    assert_equal(second.accept_errno(), Int32(0))
    _ = second.take_listener()
    _ = clients^
    _ = fd^
    _ = rt^
    if exists(path):
        remove(path)
    chdir(home)


def test_failed_accept_ends_the_acceptor_with_its_errno_and_listener() raises:
    """An accept the kernel refuses (here on a socket that does not listen)
    ends the acceptor's step with no socket, the errno, and the listener,
    for the program to decide on."""
    var rt = _runtime(1)
    var reactor = rt.reactor()
    var pair = unix_socketpair()
    var not_listening = TcpListener.from_listening_fd(pair.first.raw(), owns_fd=False)
    var end = _join(rt.spawn(_Task.acceptor(TaskListener(not_listening^, reactor))))
    assert_not_equal(end.accept_errno(), Int32(0))
    assert_equal(end.accepted_count(), 0)
    var listener = end.take_listener()
    var message = String()
    try:
        _ = end.take_listener()
    except e:
        message = String(e)
    assert_equal(message, "HttpTaskEnd.take_listener: no listener")
    _ = listener^
    _ = pair^
    _ = rt^


def test_cancelled_acceptor_frees_its_listener() raises:
    """An acceptor parked with no connection is cancelled from outside: it
    ends CANCELLED, and its listener's registration is freed."""
    var rt = _runtime(1)
    var reactor = rt.reactor()
    var listener = TaskListener.bind(reactor, inet_loopback_be(), UInt16(0), Int32(8))
    var acceptor = rt.spawn(_Task.acceptor(listener^))
    while rt.metrics().parked_workers != 1 or rt.metrics().live_tasks != 1:
        cpu_pause()
    acceptor.cancel()
    assert_equal(acceptor^.join().kind(), OUTCOME_CANCELLED)
    while rt.metrics().registrations != 0:
        cpu_pause()
    _ = rt^


# -----------------------------------------------------------------------------
# By hand.
# -----------------------------------------------------------------------------


def _by_hand(mut reactor: SharedReactor, mut pair_end: OwnedFd, config: HttpServerConfig) raises -> _Task:
    var board = ArcPointer[_Board](_Board())
    return _Task.connection(_take(pair_end), reactor, _Echo(board), config)


def test_pipelined_requests_are_answered_in_order() raises:
    """Three requests in one write, the last a HEAD, are answered in order,
    the HEAD with its head only; with nothing more to read the task parks,
    and when the peer closes it finishes."""
    var reactor = SharedReactor(max_registrations=2)
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    _send(pair.second.raw(), _get("/a") + _get("/bb") + "HEAD /ccc HTTP/1.1\r\nhost: t\r\n\r\n")
    assert_equal(_run_by_hand(task), TASK_STEP_PARKED)
    var want = _ok("/a") + _ok("/bb") + "HTTP/1.1 200 OK\r\ncontent-length: 4\r\n\r\n"
    assert_equal(_recv(pair.second.raw(), want.byte_length()), want)
    _ = _take(pair.second)
    assert_equal(_run_by_hand(task), TASK_STEP_DONE)


def test_no_content_answer_gets_no_content_length() raises:
    """A 204 answer goes out with no `content-length` (RFC 9110 §8.6), and
    the request pipelined after it is still answered in order."""
    var reactor = SharedReactor(max_registrations=2)
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    _send(pair.second.raw(), _get("/none") + _get("/a"))
    assert_equal(_run_by_hand(task), TASK_STEP_PARKED)
    var want = String("HTTP/1.1 204 No Content\r\n\r\n") + _ok("/a")
    assert_equal(_recv(pair.second.raw(), want.byte_length()), want)
    _ = task^  # the task and both ends live until the reads are done
    _ = pair^


def test_connection_close_and_max_requests_end_the_connection_after_the_answer() raises:
    """A `Connection: close` request's answer says so, and the task closes the
    socket after it. With `max_requests` 1, the first answer says
    `connection: close` and the pipelined request after it is not answered."""
    var reactor = SharedReactor(max_registrations=2)
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    _send(pair.second.raw(), _get("/x", "connection: close\r\n"))
    assert_equal(_run_by_hand(task), TASK_STEP_DONE)
    assert_equal(_recv_to_end(pair.second.raw()), _ok("/x", close=True))
    _ = pair^  # the test's end lives until its read is done

    var config = _config()
    config.limits.max_requests = 1
    var pair2 = unix_socketpair()
    var task2 = _by_hand(reactor, pair2.first, config)
    _send(pair2.second.raw(), _get("/y") + _get("/z"))
    assert_equal(_run_by_hand(task2), TASK_STEP_DONE)
    assert_equal(_recv_to_end(pair2.second.raw()), _ok("/y", close=True))
    _ = pair2^


def test_refused_requests_are_answered_with_their_status_and_closed() raises:
    """Each request this shape refuses is answered with its static status
    (which says `Connection: close`), and the socket is closed after it: a
    head the parser refuses (400: a header line with no colon), a head past `max_total_header_bytes`
    (431), a `Content-Length` past `max_body_bytes` (413), a chunked body
    (501), a dispatcher that raises (500), and `Expect: 100-continue` with
    `enable_expect_continue` off (417)."""
    var config = _config()
    config.max_total_header_bytes = 64
    config.max_body_bytes = 16
    var cases = List[String]()
    var statuses = List[UInt16]()
    cases.append("GET / HTTP/1.1\r\nno colon\r\n\r\n")
    statuses.append(UInt16(400))
    # 76 bytes: past the 64 of `max_total_header_bytes` with no blank line,
    # and within the 84 the task reads, so it closes with nothing unread
    # (a close with bytes unread is a reset; the module header says so).
    cases.append("GET /" + _repeat("x", 60) + " HTTP/1.1\r\n")
    statuses.append(UInt16(431))
    cases.append(_get("/body", "content-length: 17\r\n"))
    statuses.append(UInt16(413))
    cases.append(_get("/body", "transfer-encoding: chunked\r\n"))
    statuses.append(UInt16(501))
    cases.append(_get("/fail"))
    statuses.append(UInt16(500))
    var reactor = SharedReactor(max_registrations=2)
    for i in range(len(cases)):
        var pair = unix_socketpair()
        var task = _by_hand(reactor, pair.first, config)
        _send(pair.second.raw(), cases[i])
        assert_equal(_run_by_hand(task), TASK_STEP_DONE)
        assert_equal(_recv_to_end(pair.second.raw()), _refused(statuses[i]))
        _ = pair^  # the test's end lives until its read is done

    var no_continue = _config()
    no_continue.enable_expect_continue = False
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, no_continue)
    _send(pair.second.raw(), _get("/body", "content-length: 4\r\nexpect: 100-continue\r\n"))
    assert_equal(_run_by_hand(task), TASK_STEP_DONE)
    assert_equal(_recv_to_end(pair.second.raw()), _refused(UInt16(417)))
    _ = pair^


def test_expect_continue_gets_100_continue_before_the_body() raises:
    """A request that asks `Expect: 100-continue` gets `100 Continue` while
    its body is unread, then the answer once the body comes."""
    var reactor = SharedReactor(max_registrations=2)
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    _send(pair.second.raw(), _get("/body", "content-length: 4\r\nexpect: 100-continue\r\n"))
    assert_equal(_run_by_hand(task), TASK_STEP_PARKED)
    var interim = String("HTTP/1.1 100 Continue\r\n\r\n")
    assert_equal(_recv(pair.second.raw(), interim.byte_length()), interim)
    _send(pair.second.raw(), "abcd")
    assert_equal(_run_by_hand(task), TASK_STEP_PARKED)
    assert_equal(_recv(pair.second.raw(), _ok("abcd").byte_length()), _ok("abcd"))
    _ = task^  # the task and both ends live until the reads are done
    _ = pair^


def test_peer_gone_ends_the_connection_with_nothing_answered() raises:
    """A peer that closes with half a request ends the task with nothing
    answered; one that closes after a whole request makes the write of its
    answer fail, which ends the task too."""
    var reactor = SharedReactor(max_registrations=2)
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    _send(pair.second.raw(), "GET /half HTT")
    _ = _take(pair.second)
    assert_equal(_run_by_hand(task), TASK_STEP_DONE)

    var pair2 = unix_socketpair()
    var task2 = _by_hand(reactor, pair2.first, _config())
    _send(pair2.second.raw(), _get("/gone"))
    _ = _take(pair2.second)
    assert_equal(_run_by_hand(task2), TASK_STEP_DONE)


def test_spent_budget_makes_each_operation_yield() raises:
    """With the step's budget spent, the acceptor's accept, a connection's
    read and a connection's write each report yield, and the step yields;
    the next step, with a fresh budget, goes on where it stopped."""
    var reactor = SharedReactor(max_registrations=4)
    var listener = TaskListener.bind(reactor, inet_loopback_be(), UInt16(0), Int32(8))
    var acceptor = _Task.acceptor(listener^)
    var spent = StepIo()
    for _ in range(COOP_BUDGET):
        spent._spend()
    assert_equal(acceptor.step(spent).kind(), TASK_STEP_YIELDED)

    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    assert_equal(task.step(spent).kind(), TASK_STEP_YIELDED)  # the read
    _send(pair.second.raw(), _get("/w"))
    var one_left = StepIo()
    for _ in range(COOP_BUDGET - 1):
        one_left._spend()
    assert_equal(task.step(one_left).kind(), TASK_STEP_YIELDED)  # the write
    assert_equal(_run_by_hand(task), TASK_STEP_PARKED)
    assert_equal(_recv(pair.second.raw(), _ok("/w").byte_length()), _ok("/w"))
    _ = task^  # the task and both ends live until the reads are done
    _ = pair^


def test_connection_on_a_blocking_socket_parks_a_full_write_and_resumes_it() raises:
    """A connection is handed a socket that blocks (a socket pair is made
    blocking) and makes it non-blocking: an answer larger than the socket's
    buffer fills it and the step parks on the write, where a send to a
    blocking socket would hold the thread until the peer reads (macOS's
    send(2) does not take MSG_DONTWAIT as a reason not to wait for room).
    Each step after the peer reads writes more, and the whole answer
    arrives in order before the task finishes."""
    var reactor = SharedReactor(max_registrations=2)
    var pair = unix_socketpair()
    var raw = pair.first.raw()
    var nonblock = _nonblock_bit()
    assert_equal(_status_flags(raw) & nonblock, Int32(0))
    var task = _by_hand(reactor, pair.first, _config())
    assert_equal(_status_flags(raw) & nonblock, nonblock, "the connection's socket must not block")
    set_nonblocking(pair.second.raw())
    _send(pair.second.raw(), _get("/big", "connection: close\r\n"))
    var got = List[UInt8]()
    var parks = 0
    while _run_by_hand(task) == TASK_STEP_PARKED:
        parks += 1
        # Parked on a full buffer: the peer always finds bytes to read.
        assert_true(_drain_ready(pair.second.raw(), got) > 0, "a parked write left nothing to read")
    assert_true(parks > 0, "the answer is larger than the socket's buffer")
    got.extend(_recv_bytes_to_end(pair.second.raw()))
    _assert_big_answer(got)
    _ = pair^


def test_connection_on_a_descriptor_that_is_not_open_is_refused() raises:
    """A connection handed a descriptor that is not open cannot make it
    non-blocking: making the task raises, naming the descriptor, and
    nothing is registered."""
    var reactor = SharedReactor(max_registrations=1)
    var board = ArcPointer[_Board](_Board())
    var message = String()
    try:
        _ = _Task.connection(OwnedFd(Int32(-1)), reactor, _Echo(board), _config())
    except e:
        message = String(e)
    assert_equal(message, "set_nonblocking: fcntl(2) failed on descriptor -1")
    # The table's one entry is still free.
    var pair = unix_socketpair()
    var task = _by_hand(reactor, pair.first, _config())
    _ = task^
    _ = pair^


def test_connection_past_the_registration_limit_is_refused() raises:
    """With the reactor's table full, making a connection raises with
    `RegistrationLimitError`'s message, and its socket is closed."""
    var reactor = SharedReactor(max_registrations=1)
    var pair = unix_socketpair()
    var first = _by_hand(reactor, pair.first, _config())
    var other = unix_socketpair()
    var message = String()
    try:
        _ = _by_hand(reactor, other.first, _config())
    except e:
        message = String(e)
    assert_equal(
        message,
        "work-stealing runtime: registration limit reached (max_registrations=1)",
    )
    assert_equal(_recv_to_end(other.second.raw()), "")
    _ = other^  # the test's end lives until its read is done
    _ = first^
    _ = pair^


def main() raises:
    print("test_each_accepted_connection_is_served_by_its_own_task")
    test_each_accepted_connection_is_served_by_its_own_task()
    print("test_connection_resumes_on_another_worker_while_its_worker_is_held")
    test_connection_resumes_on_another_worker_while_its_worker_is_held()
    print("test_connection_on_a_blocking_socket_parks_a_full_write_and_resumes_it")
    test_connection_on_a_blocking_socket_parks_a_full_write_and_resumes_it()
    print("test_answer_larger_than_the_socket_buffer_parks_until_the_peer_reads")
    test_answer_larger_than_the_socket_buffer_parks_until_the_peer_reads()
    print("test_acceptor_takes_at_most_a_batch_and_leaves_the_rest_queued")
    test_acceptor_takes_at_most_a_batch_and_leaves_the_rest_queued()
    print("test_failed_accept_ends_the_acceptor_with_its_errno_and_listener")
    test_failed_accept_ends_the_acceptor_with_its_errno_and_listener()
    print("test_cancelled_acceptor_frees_its_listener")
    test_cancelled_acceptor_frees_its_listener()
    print("test_pipelined_requests_are_answered_in_order")
    test_pipelined_requests_are_answered_in_order()
    print("test_no_content_answer_gets_no_content_length")
    test_no_content_answer_gets_no_content_length()
    print("test_connection_close_and_max_requests_end_the_connection_after_the_answer")
    test_connection_close_and_max_requests_end_the_connection_after_the_answer()
    print("test_refused_requests_are_answered_with_their_status_and_closed")
    test_refused_requests_are_answered_with_their_status_and_closed()
    print("test_expect_continue_gets_100_continue_before_the_body")
    test_expect_continue_gets_100_continue_before_the_body()
    print("test_peer_gone_ends_the_connection_with_nothing_answered")
    test_peer_gone_ends_the_connection_with_nothing_answered()
    print("test_spent_budget_makes_each_operation_yield")
    test_spent_budget_makes_each_operation_yield()
    print("test_connection_on_a_descriptor_that_is_not_open_is_refused")
    test_connection_on_a_descriptor_that_is_not_open_is_refused()
    print("test_connection_past_the_registration_limit_is_refused")
    test_connection_past_the_registration_limit_is_refused()
    print("PASS http_server task_server")
