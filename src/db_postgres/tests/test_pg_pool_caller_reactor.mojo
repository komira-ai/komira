"""db_postgres.pg_pool: a pool opened on its caller's reactor.

A worker thread of `WorkStealingRuntime` is marked as one that drives a
runtime (async_rt/runtime/nested_runtime.mojo): a `BlockingRuntime` built on
it raises `NestedRuntimeError`. So a library that starts a private
`BlockingRuntime` inside a call fails on such a worker, and the pool here
opens its connections on the reactor its caller hands it.

The fake server is a forked child process listening on a loopback port the
kernel chose (port 0), forked before any runtime thread starts. It serves
the scripted number of connections in plaintext (`PgTlsMode.disable()`), in
the order the client dials them: the StartupMessage, SCRAM-SHA-256 (checking
the client's proof against the password), the startup's tail, then the
simple queries BEGIN and COMMIT, until the client's Terminate or close. Its
exit status says what it saw, one code per expectation.

What each test holds:

  1. A task on a worker of `WorkStealingRuntime` opens a pool of two
     connections and runs BEGIN and COMMIT on one: the task ends DONE, not
     with `NestedRuntimeError`; it ran on a marked worker thread; the pool
     holds two connections from two handshakes; the fake saw both logins,
     BEGIN then COMMIT on the first connection and nothing on the second.
  2. A synchronous caller opens the same pool on the reactor of the
     `BlockingRuntime` it built, on a thread that drives no runtime, with
     the same result.
  3. When the second login is refused, `PgPool.connect` raises the
     server's refusal by its full text, and the first connection, already
     open, is closed as the call unwinds, with nothing sent on it.
  4. A pool of zero connections, or of a negative number, is refused by
     its full message before any dial.
  5. The `PooledResource` factory `PgDatabase.pooled_connect`, and through
     it `db`'s generic `Pool[PgDatabase].connect`, has no reactor to open a
     connection on: it raises `POOLED_CONNECT_NEEDS_REACTOR` by its full
     text and dials nothing.
"""

from std.ffi import external_call
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import close_fd, wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from db.pool import Pool
from encoding import base64_decode, base64_encode

from db_postgres.pg_driver import PgDatabase, POOLED_CONNECT_NEEDS_REACTOR
from db_postgres.pg_pool import PgPool
from db_postgres.wire.pg_config import PgConfig, PgTlsMode
from db_postgres.wire.pgwire import encode_startup, put_i32_be
from db_postgres.wire.scram import compute_scram_client, scram_field

comptime BRT = BlockingRuntime[NoopSink]

comptime _HOST = "127.0.0.1"
comptime _USER = "app"
comptime _PASSWORD = "the password the fake server checks"
comptime _DATABASE = "crm"
comptime _SALT_B64 = "c2FsdC1vZi10aGUtZmFrZQ=="  # "salt-of-the-fake"
comptime _ITERATIONS = 4096
comptime _POOL_SIZE = 2

# No connection's login is refused.
comptime _REFUSE_NONE = -1

# The fake server's exit codes.
comptime _OK: Int32 = 0
comptime _BAD_STARTUP: Int32 = 12  # the StartupMessage differs
comptime _BAD_SASL: Int32 = 13  # the SASL messages are not SCRAM-SHA-256's
comptime _BAD_PROOF: Int32 = 14  # the client's proof does not match the password
comptime _BAD_QUERY: Int32 = 15  # the statements differ from the script's
comptime _SENT_AFTER_REFUSAL: Int32 = 16  # bytes after a refused login
comptime _RAISED: Int32 = 99


# -----------------------------------------------------------------------------
# Processes
# -----------------------------------------------------------------------------
def _fork() raises -> Int32:
    """libc fork(), after flushing stdio so the child does not print the
    parent's buffered lines again. 0 in the child, its pid in the parent."""
    # FFI-BOUNDARY: libc `fflush(NULL)` and `fork()`, called only from this
    # test's process helpers. `fflush` is passed a null stream (the integer
    # 0), which means every open stream; no Mojo pointer crosses. `fork`
    # takes no argument and returns a pid; nothing is owned or freed.
    _ = external_call["fflush", Int32](Int(0))
    var pid = external_call["fork", Int32]()
    if pid < 0:
        raise Error("fork failed")
    return pid


def _exit_child(code: Int32):
    """libc _exit(): the child leaves without running the parent's
    destructors or at-exit handlers."""
    # FFI-BOUNDARY: libc `_exit(code)` takes the exit code by value and does
    # not return; no pointer crosses, nothing is owned or freed.
    external_call["_exit", NoneType](code)


def _child_status(pid: Int32) raises -> Int32:
    """The exit code of the child `pid`, once it has ended; -1 when it did
    not exit normally."""
    var status = List[Int32](length=1, fill=Int32(0))
    # FFI-BOUNDARY: libc `waitpid(pid, &status, 0)`. Mojo owns `status` (a
    # one-element List, freed by its own destructor when this function
    # returns); libc borrows a pointer to its one Int32 only for the call,
    # writes the status word there, and keeps no pointer after it returns.
    # SAFETY: `status` holds one Int32 and outlives the call; waitpid
    # writes the status word there and keeps no pointer.
    var r = external_call["waitpid", Int32](pid, status.unsafe_ptr(), Int32(0))
    if r != pid:
        raise Error("waitpid failed")
    var st = Int(status[0])
    if (st & 0x7F) != 0:
        return Int32(-1)
    return Int32((st >> 8) & 0xFF)


# -----------------------------------------------------------------------------
# The fake server's side of a plaintext connection
# -----------------------------------------------------------------------------
def _read_some(fd: Int32, max_bytes: Int) raises -> List[UInt8]:
    """Up to `max_bytes` bytes, waiting for the first; empty at the end of
    the stream (or a reset)."""
    var scratch = Array[UInt8, 16384](fill=0)
    var cap = max_bytes if max_bytes < 16384 else 16384
    var out = List[UInt8]()
    for _ in range(1_000_000):
        var r = try_io_read(fd, Span[UInt8](scratch)[0:cap])
        if r.is_error():
            return out^
        if r.is_would_block():
            _ = wait_readable(fd, Int32(-1), -1)
            continue
        for i in range(Int(r.value())):
            out.append(scratch[i])
        return out^
    raise Error("read_some: no progress")


def _read_exact(fd: Int32, n: Int) raises -> List[UInt8]:
    """Exactly `n` bytes; raises at the end of the stream before them."""
    var out = List[UInt8]()
    while len(out) < n:
        var part = _read_some(fd, n - len(out))
        if len(part) == 0:
            raise Error("end of stream")
        out.extend(part^)
    return out^


def _send(fd: Int32, data: List[UInt8]) raises:
    var off = 0
    for _ in range(1_000_000):
        if off == len(data):
            return
        var r = try_io_write(fd, Span[UInt8](data)[off:])
        if r.is_error():
            raise Error("server send failed")
        if r.is_ready():
            off += Int(r.value())
    raise Error("server send did not finish")


def _be32(b: List[UInt8], off: Int) -> Int:
    return (
        (Int(b[off]) << 24)
        | (Int(b[off + 1]) << 16)
        | (Int(b[off + 2]) << 8)
        | Int(b[off + 3])
    )


def _same(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _text(b: List[UInt8], start: Int, end: Int) -> String:
    var s = String("")
    for i in range(start, end):
        s += chr(Int(b[i]))
    return s^


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    for c in s.as_bytes():
        out.append(c)
    return out^


def _backend(t: String, body: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(t.as_bytes()[0])
    put_i32_be(out, Int32(len(body) + 4))
    out.extend(Span[UInt8](body))
    return out^


def _auth(code: Int32, payload: String) -> List[UInt8]:
    var body = List[UInt8]()
    put_i32_be(body, code)
    body.extend(_bytes(payload))
    return _backend("R", body)


def _read_message(fd: Int32, want: UInt8) raises -> List[UInt8]:
    """The body of the next frontend message; raises unless its type is
    `want`."""
    var head = _read_exact(fd, 5)
    if head[0] != want:
        raise Error("unexpected message type")
    return _read_exact(fd, _be32(head, 1) - 4)


# -----------------------------------------------------------------------------
# The fake server's script
# -----------------------------------------------------------------------------
def _login(fd: Int32, refuse: Bool) raises -> Int32:
    """From the StartupMessage to ReadyForQuery; or, when `refuse`, the
    StartupMessage answered with FATAL 28P01 and the client's close."""
    var head = _read_exact(fd, 4)
    var startup = head.copy()
    startup.extend(_read_exact(fd, _be32(head, 0) - 4))
    if not _same(startup, encode_startup(String(_USER), String(_DATABASE))):
        return _BAD_STARTUP
    if refuse:
        var fields = List[UInt8]()
        fields.extend(_bytes("SFATAL"))
        fields.append(0)
        fields.extend(_bytes("C28P01"))
        fields.append(0)
        fields.extend(_bytes("Mpassword authentication failed"))
        fields.append(0)
        fields.append(0)
        _send(fd, _backend("E", fields))
        return _OK if len(_read_some(fd, 16384)) == 0 else _SENT_AFTER_REFUSAL

    # AuthenticationSASL, offering SCRAM-SHA-256.
    var sasl = List[UInt8]()
    put_i32_be(sasl, Int32(10))
    sasl.extend(_bytes("SCRAM-SHA-256"))
    sasl.append(0)
    sasl.append(0)
    _send(fd, _backend("R", sasl))

    # SASLInitialResponse: the mechanism, then the client-first message.
    var initial = _read_message(fd, UInt8(ord("p")))
    var nul = 0
    while nul < len(initial) and initial[nul] != 0:
        nul += 1
    if _text(initial, 0, nul) != "SCRAM-SHA-256" or len(initial) < nul + 8:
        return _BAD_SASL
    if _text(initial, nul + 5, nul + 8) != "n,,":
        return _BAD_SASL
    var first_bare = _text(initial, nul + 8, len(initial))
    var client_nonce = scram_field(first_bare, String("r="))
    var server_first = (
        String("r=")
        + client_nonce
        + "fake-server-nonce,s="
        + _SALT_B64
        + ",i="
        + String(_ITERATIONS)
    )
    _send(fd, _auth(Int32(11), server_first))

    # SASLResponse: the client-final message and its proof.
    var response = _read_message(fd, UInt8(ord("p")))
    var client_final = _text(response, 0, len(response))
    var without_proof = String("c=biws,r=") + scram_field(
        client_final, String("r=")
    )
    var proof = scram_field(client_final, String("p="))
    if client_final != without_proof + ",p=" + proof:
        return _BAD_SASL
    var salt = base64_decode(String(_SALT_B64))
    var expected = compute_scram_client(
        String(_PASSWORD),
        Span[UInt8](salt),
        _ITERATIONS,
        first_bare + "," + server_first + "," + without_proof,
    )
    if expected.client_proof_b64 != proof:
        return _BAD_PROOF
    var tail = _auth(
        Int32(12),
        String("v=") + base64_encode(Span[UInt8](expected.server_signature)),
    )
    tail.extend(_auth(Int32(0), String("")))
    var key = List[UInt8]()
    put_i32_be(key, Int32(4242))
    put_i32_be(key, Int32(77))
    tail.extend(_backend("K", key))
    tail.extend(_backend("Z", _bytes("I")))
    _send(fd, tail)
    return _OK


def _statements(fd: Int32) raises -> List[String]:
    """The simple queries the client sends on `fd`, each answered with its
    command tag and ReadyForQuery, until its Terminate or its close. Any
    other message is recorded as `?`."""
    var seen = List[String]()
    for _ in range(64):
        var head = _read_some(fd, 5)
        if len(head) == 0:
            return seen^
        if len(head) < 5:
            head.extend(_read_exact(fd, 5 - len(head)))
        var body = _read_exact(fd, _be32(head, 1) - 4)
        if head[0] == UInt8(ord("X")):
            return seen^
        if head[0] != UInt8(ord("Q")):
            seen.append(String("?"))
            return seen^
        var sql = _text(body, 0, len(body) - 1)
        seen.append(sql)
        var tag = _bytes(sql)
        tag.append(0)
        var answer = _backend("C", tag)
        answer.extend(_backend("Z", _bytes("T" if sql == "BEGIN" else "I")))
        _send(fd, answer)
    return seen^


def _accept(mut listener: TcpListener) raises -> Int32:
    _ = wait_readable(listener.fd(), Int32(-1), -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        raise Error("accept failed")
    return Int32(Int(accepted.value()))


def _serve(listener_fd: Int32, connections: Int, refuse_at: Int) -> Int32:
    """The child's whole run: accept `connections` connections in turn and
    log each in; then read what each sent. The first must send BEGIN, then
    COMMIT; every other, nothing. When `refuse_at` is a connection's index
    its login is refused and no later connection is expected; every
    connection before it must end with nothing sent."""
    try:
        var listener = TcpListener(listener_fd)
        var fds = List[Int32]()
        for i in range(connections):
            var fd = _accept(listener)
            fds.append(fd)
            var code = _login(fd, i == refuse_at)
            if code != _OK:
                return code
            if i == refuse_at:
                break
        for i in range(len(fds)):
            if i == refuse_at:
                continue
            var seen = _statements(fds[i])
            if i == 0 and refuse_at == _REFUSE_NONE:
                if len(seen) != 2 or seen[0] != "BEGIN" or seen[1] != "COMMIT":
                    return _BAD_QUERY
            elif len(seen) != 0:
                return _BAD_QUERY
        return _OK
    except e:
        print("  fake server raised:", e, flush=True)
        return _RAISED


struct _FakeServer(Movable):
    """A forked fake server on a loopback port the kernel chose."""

    var pid: Int32
    var port: UInt16
    var listener: TcpListener

    def __init__(out self, connections: Int, refuse_at: Int) raises:
        self.listener = TcpListener.bind_loopback(
            port=UInt16(0), backlog=Int32(4)
        )
        self.port = self.listener.local_port()
        self.pid = _fork()
        if self.pid == 0:
            _exit_child(_serve(self.listener.fd(), connections, refuse_at))

    def finish(var self) raises -> Int32:
        """The child's exit code, once it has ended. A connection is dialled
        and dropped first, so a child still waiting to accept (the client
        dialled fewer than it expects) reads its end and exits instead of
        waiting on."""
        var reactor = _own_reactor()
        try:
            var nudge = TcpStream.connect_loopback[NoopSink](reactor, self.port)
            _ = nudge^
        except:
            pass  # the child has ended; nothing waits on a dial
        var code = _child_status(self.pid)
        _ = self^
        return code


def _own_reactor() raises -> Reactor[NoopSink]:
    """A reactor of the caller's own, on the host's backend. A reactor is
    not a runtime: building one on a marked thread is not refused."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _config(port: UInt16) -> PgConfig:
    var config = PgConfig(
        String(_HOST), port, String(_USER), String(_PASSWORD), String(_DATABASE)
    )
    config.tls = PgTlsMode.disable()
    return config^


# -----------------------------------------------------------------------------
# What the caller does with the pool
# -----------------------------------------------------------------------------
struct _Opened(Movable):
    """What the caller saw: the pool's size and handshakes, and whether its
    thread is marked as one that drives a runtime."""

    var size: Int
    var connects_made: Int
    var on_worker: Bool

    def __init__(out self, size: Int, connects_made: Int, on_worker: Bool):
        self.size = size
        self.connects_made = connects_made
        self.on_worker = on_worker


def _open_and_commit(
    mut reactor: Reactor[NoopSink], port: UInt16
) raises -> _Opened:
    """Open the pool on `reactor`, run BEGIN and COMMIT on its first
    connection, give it back and close the pool."""
    var pool = PgPool.connect[BRT](reactor, _config(port), _POOL_SIZE)
    var lease = pool.checkout()
    var db = pool.take(lease)
    db.begin[BRT](reactor)
    db.commit[BRT](reactor)
    pool.give_back(lease, db^)
    var opened = _Opened(
        pool.size(), pool.connects_made(), thread_drives_runtime()
    )
    pool.close()
    return opened^


struct _OpenPool(StealableTask):
    """One step: open the pool against the fake on `port` on a reactor of
    the task's own, run a transaction, close it. A raise ends the task with
    its message."""

    comptime Output = _Opened

    var port: UInt16

    def __init__(out self, port: UInt16):
        self.port = port

    def step(mut self, mut io: StepIo) -> TaskStep[_Opened]:
        try:
            var reactor = _own_reactor()
            return TaskStep[_Opened].done(_open_and_commit(reactor, self.port))
        except e:
            return TaskStep[_Opened].error(String(e))


# =============================================================================
# 1. A task on a worker of WorkStealingRuntime
# =============================================================================
def test_a_task_on_work_stealing_runtime_opens_a_pool_and_commits() raises:
    var server = _FakeServer(_POOL_SIZE, _REFUSE_NONE)
    var rt = WorkStealingRuntime[_OpenPool](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=8,
            max_tasks=4,
            worker_threads=Optional[Int](2),
        )
    )
    var handle = rt.spawn(_OpenPool(server.port))
    var outcome = handle^.join()
    _ = rt^
    var code = server^.finish()
    assert_equal(outcome.message(), "")
    assert_equal(outcome.kind(), OUTCOME_DONE)
    var opened = outcome.take_value()
    assert_true(opened.on_worker, msg="the task ran on a marked worker")
    assert_equal(opened.size, _POOL_SIZE)
    assert_equal(opened.connects_made, _POOL_SIZE)
    assert_equal(code, _OK, "fake server exit code")
    print("  ok: a task on WorkStealingRuntime opens a pool and commits")


# =============================================================================
# 2. A synchronous caller and its BlockingRuntime
# =============================================================================
def test_a_synchronous_caller_opens_the_pool_on_its_runtime_reactor() raises:
    var server = _FakeServer(_POOL_SIZE, _REFUSE_NONE)
    var raised = String("")
    var opened = _Opened(0, 0, True)
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    try:
        opened = _open_and_commit(reactor, server.port)
    except e:
        raised = String(e)
    _ = rt^
    var code = server^.finish()
    assert_equal(raised, "")
    assert_false(opened.on_worker, msg="the test thread drives no runtime")
    assert_equal(opened.size, _POOL_SIZE)
    assert_equal(opened.connects_made, _POOL_SIZE)
    assert_equal(code, _OK, "fake server exit code")
    print("  ok: a synchronous caller opens the pool on its runtime's reactor")


# =============================================================================
# 3. A refused login
# =============================================================================
def test_a_refused_second_login_raises_and_closes_the_first() raises:
    var server = _FakeServer(_POOL_SIZE, 1)
    var raised = String("")
    var reactor = _own_reactor()
    try:
        var pool = PgPool.connect[BRT](reactor, _config(server.port), _POOL_SIZE)
        pool.close()
    except e:
        raised = String(e)
    var code = server^.finish()
    assert_equal(raised, "PgError[FATAL 28P01]: password authentication failed")
    assert_equal(code, _OK, "fake server exit code")
    print("  ok: a refused second login raises, and the first is closed")


# =============================================================================
# 4. A pool of no connections
# =============================================================================
def _size_refusal(size: Int) raises -> String:
    var reactor = _own_reactor()
    try:
        var pool = PgPool.connect[BRT](reactor, _config(UInt16(0)), size)
        pool.close()
    except e:
        return String(e)
    return String("")


def test_a_pool_of_no_connections_is_refused_before_any_dial() raises:
    assert_equal(
        _size_refusal(0), "PgPool.connect: size must be > 0 (got 0)"
    )
    assert_equal(
        _size_refusal(-1), "PgPool.connect: size must be > 0 (got -1)"
    )
    print("  ok: a pool of no connections is refused before any dial")


# =============================================================================
# 5. The PooledResource factory has no reactor
# =============================================================================
def test_the_pool_factory_without_a_reactor_refuses_by_name() raises:
    var direct = String("")
    try:
        var db = PgDatabase.pooled_connect(_config(UInt16(0)))
        db.close()
    except e:
        direct = String(e)
    assert_equal(direct, String(POOLED_CONNECT_NEEDS_REACTOR))
    var generic = String("")
    try:
        var pool = Pool[PgDatabase].connect(_config(UInt16(0)), 1)
        pool.close()
    except e:
        generic = String(e)
    assert_equal(generic, String(POOLED_CONNECT_NEEDS_REACTOR))
    assert_equal(
        direct,
        "PgDatabase.pooled_connect: a Postgres connection opens on its"
        " caller's reactor; open the pool with PgPool.connect[RT](reactor,"
        " config, size)",
    )
    print("  ok: the pool factory without a reactor refuses by name")


def main() raises:
    test_a_task_on_work_stealing_runtime_opens_a_pool_and_commits()
    test_a_synchronous_caller_opens_the_pool_on_its_runtime_reactor()
    test_a_refused_second_login_raises_and_closes_the_first()
    test_a_pool_of_no_connections_is_refused_before_any_dial()
    test_the_pool_factory_without_a_reactor_refuses_by_name()
