# =============================================================================
# http_server.task_server — an HTTP/1.1 server with one task per connection on
# the shared reactor of the work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md, "Where generic code assumes a task
# stays on its worker". `HttpServer` (server.mojo) owns one per-core
# `Reactor`, the connection slab and one read buffer: one thread serves every
# connection. On `WorkStealingRuntime` each connection is its own task,
# `HttpTask.connection`: it owns its socket and the socket's `Registration`
# of the runtime's shared reactor, its buffers and a copy of the dispatcher,
# and parks in the registration's waiter field when it would block. Any
# worker runs its next step; a worker held off its CPU holds none of the
# other connections.
#
# Accepting is a task too, `HttpTask.acceptor`, so it also waits on the
# shared reactor: it owns the `TaskListener` (the listening socket and its
# registration), parks until a connection comes, accepts what is ready (at
# most ACCEPT_BATCH_MAX), and finishes with the listener and the accepted
# sockets (`HttpTaskEnd`). A step cannot spawn a task, and a library never
# names the runtime, so the program spawns: one connection task per
# accepted socket, then the next acceptor with the listener.
#
#   var reactor = rt.reactor()
#   var listener = TaskListener.bind(reactor, inet_loopback_be(), 0, 128)
#   while serving:
#       var end = rt.spawn(HttpTask[D].acceptor(listener^)).join() ...
#       for each accepted fd:
#           rt.spawn(HttpTask[D].connection(fd^, reactor, d.copy(), config))
#       listener = end.take_listener()
#
# (README.md has it as a complete program.) A spawn past the runtime's
# `max_tasks` raises `TaskLimitError`; the program then drops the socket, which
# closes it: the runtime's task limit is the connection limit.
#
# A connection task, each step, as long as it can go on without blocking:
#
#   write   what it has to send, until all of it is written.
#   answer  a whole request in its buffer: the dispatcher's response goes
#           out with a `content-length` (the body is whole; one is added
#           when the response has none, except to a 1xx, 204 or 304
#           answer), and only the head for a HEAD
#           request. Pipelined requests are answered in
#           order, each after the one before is written.
#   read    more bytes, up to the buffer's limit.
#
# It parks on the write when the socket's buffer is full, and on the read
# when it has no request; a park that an edge beat makes it try again. The
# cooperative budget makes it yield. It finishes when the peer closes, when
# a read or a write fails, or once it has written its last answer: a
# `Connection: close` request's, the answer to the `max_requests`-th request
# (`ConnectionLimits`; it says `connection: close`), or a refusal. It closes
# its socket as it finishes.
#
# Refusals, each answered with `build_error_response_bytes` (which says
# `Connection: close`) before the task finishes:
#
#   the parser's status   a request head the parser refuses (400, 414; 431
#                         for a head past `max_total_header_bytes`; 413
#                         for a `Content-Length` past `max_body_bytes`;
#                         ...);
#   417                   an `Expect: 100-continue` request when
#                         `enable_expect_continue` is off;
#   501                   a chunked request body, which this shape does not
#                         read;
#   500                   the dispatcher raised.
#
# A refusal closes the socket with the refused request's later bytes unread
# when they did not fit in the buffer, and the kernel then answers the peer
# with a reset, which may drop the end of the refusal. This shape has no
# lingering close.
#
# A `Expect: 100-continue` request gets `100 Continue` before its body is
# read. Bounds: a connection holds at most the largest request the parser
# takes (`max_total_header_bytes`, its blank line, `max_body_bytes`) before
# it answers; the runtime bounds the tasks and the registrations.
#
# What the dispatcher is. A `TaskDispatcher` answers a whole request with a
# whole response, without waiting: it is handed no reactor. Each connection
# task holds its own copy, so a copy keeps `StealableTask`'s rule on fields
# (task_cell.mojo): plain values, or shared values whose shared part is
# atomic. This shape does not serve TLS, HTTP/2, upgrades, streamed bodies or
# middleware; `HttpServer` does.
# =============================================================================

from std.builtin.swap import swap

from libc.owned_fd import OwnedFd

from async_rt.reactor.socket_io import set_nosigpipe
from async_rt.reactor.socket_setup import set_nonblocking
from async_rt.runtime.tcp_stream import TcpListener
from async_rt.work_stealing.shared_reactor import (
    IO_ERROR,
    IO_READY,
    IO_WOULD_BLOCK,
    IO_YIELD,
    Registration,
    SharedReactor,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    StealableTask,
    TaskStep,
)
from containers.slab import Slab
from http_core.codec.h1.limits import ParseLimits
from http_core.codec.h1.parser import (
    build_100_continue_bytes,
    build_error_response_bytes,
    parse_request_head,
)
from http_core.codec.types import (
    HTTP_METHOD_HEAD,
    HttpRequest,
    HttpResponse,
    serialize_response,
    serialize_response_head,
)

from http_server.server_config import HttpServerConfig


# The most connections one acceptor step takes before it finishes.
comptime ACCEPT_BATCH_MAX: Int = 64

# The bytes a connection asks the socket for in one read.
comptime READ_CHUNK_BYTES: Int = 4096

# What `HttpTask` runs.
comptime _ACCEPT: UInt8 = 0
comptime _CONNECTION: UInt8 = 1

# What `HttpTask._answer` did.
comptime _NEED_MORE: UInt8 = 0  # no whole request in the buffer yet
comptime _ANSWERED: UInt8 = 1  # bytes to write are queued


trait TaskDispatcher(Copyable, Movable, Deinitable):
    """What answers the requests of `HttpTask` connections: a whole request
    in, a whole response out, with no wait. Each connection holds its own
    copy, which keeps `StealableTask`'s rule on fields."""

    def dispatch(mut self, var req: HttpRequest) raises -> HttpResponse:
        """The response to `req`, whose body is whole. A raise is answered
        with 500, and the connection ends."""
        ...


struct TaskListener(Movable):
    """A listening TCP socket registered with the shared reactor of a
    work-stealing runtime, for an `HttpTask.acceptor` to own."""

    var _reg: Optional[Registration]
    var _listener: TcpListener

    def __init__(out self, var listener: TcpListener, mut reactor: SharedReactor) raises:
        """Own `listener` (a bound, listening, non-blocking socket) and
        register it with `reactor`. Raises with `RegistrationLimitError`'s
        message when the reactor's table is full."""
        var reg = reactor.register(listener.fd())
        self._reg = Optional[Registration](reg^)
        self._listener = listener^

    @staticmethod
    def bind(
        mut reactor: SharedReactor, ip_be: UInt32, port: UInt16, backlog: Int32
    ) raises -> TaskListener:
        """Listen on `ip_be:port` (0 for a port the kernel picks;
        `local_port` reads it) with `backlog`, registered with `reactor`."""
        return TaskListener(TcpListener.bind(ip_be, port, backlog), reactor)

    def local_port(self) raises -> UInt16:
        return self._listener.local_port()

    def __deinit__(deinit self):
        # The registration leaves the epoll set before the socket closes.
        _ = self._reg^
        _ = self._listener^


struct HttpTaskEnd(Movable):
    """What an `HttpTask` finishes with. An acceptor: its listener, the
    sockets it accepted (each a connection for the program to spawn) and,
    when the accept failed, the errno. A connection: the requests it
    answered."""

    var _listener: Optional[TaskListener]
    var _accepted: Slab[OwnedFd]
    var _accept_errno: Int32
    var _requests: Int

    def __init__(
        out self,
        var listener: Optional[TaskListener],
        var accepted: Slab[OwnedFd],
        accept_errno: Int32,
        requests: Int,
    ):
        self._listener = listener^
        self._accepted = accepted^
        self._accept_errno = accept_errno
        self._requests = requests

    def requests(self) -> Int:
        """The requests a connection answered (refusals not counted)."""
        return self._requests

    def accept_errno(self) -> Int32:
        """The errno of a failed accept that ended an acceptor's step; 0
        when none failed."""
        return self._accept_errno

    def accepted_count(self) -> Int:
        return len(self._accepted)

    def take_accepted(mut self) -> Slab[OwnedFd]:
        """The sockets an acceptor accepted, oldest first, for the program
        to make connections of."""
        var out = Slab[OwnedFd]()
        swap(out, self._accepted)
        return out^

    def take_listener(mut self) raises -> TaskListener:
        """An acceptor's listener, for the next acceptor. Raises for a
        connection's end, and once taken."""
        if not self._listener:
            raise Error("HttpTaskEnd.take_listener: no listener")
        return self._listener.take()


struct HttpTask[D: TaskDispatcher](StealableTask):
    """One task of the server shape: the acceptor, or one connection."""

    comptime Output = HttpTaskEnd

    var _kind: UInt8
    var _reg: Optional[Registration]
    var _fd: Optional[OwnedFd]
    var _listener: Optional[TaskListener]
    var _dispatcher: Optional[Self.D]
    var _limits: ParseLimits
    var _max_in: Int
    var _max_requests: Int
    var _expect_continue: Bool
    # The bytes read and not yet answered, at most `_max_in`.
    var _in: List[UInt8]
    var _chunk: List[UInt8]
    # The bytes to write, and how many of them are written.
    var _out: List[UInt8]
    var _out_off: Int
    var _served: Int
    var _closing: Bool
    var _continued: Bool

    def __init__(
        out self,
        kind: UInt8,
        var reg: Optional[Registration],
        var fd: Optional[OwnedFd],
        var listener: Optional[TaskListener],
        var dispatcher: Optional[Self.D],
        config: HttpServerConfig,
    ):
        self._kind = kind
        self._reg = reg^
        self._fd = fd^
        self._listener = listener^
        self._dispatcher = dispatcher^
        self._limits = config.to_parse_limits()
        # The head (with its blank line) and the body of the largest
        # request the parser takes.
        self._max_in = config.max_total_header_bytes + 4 + config.max_body_bytes
        self._max_requests = config.limits.max_requests
        self._expect_continue = config.enable_expect_continue
        self._in = List[UInt8]()
        self._chunk = List[UInt8]()
        self._out = List[UInt8]()
        self._out_off = 0
        self._served = 0
        self._closing = False
        self._continued = False

    @staticmethod
    def acceptor(var listener: TaskListener) -> Self:
        """A task that parks until `listener` has a connection, accepts the
        ready ones, and finishes with `listener` and them."""
        return Self(
            _ACCEPT,
            Optional[Registration](),
            Optional[OwnedFd](),
            Optional[TaskListener](listener^),
            Optional[Self.D](),
            HttpServerConfig.default_ephemeral(),
        )

    @staticmethod
    def connection(
        var fd: OwnedFd,
        mut reactor: SharedReactor,
        var dispatcher: Self.D,
        config: HttpServerConfig,
    ) raises -> Self:
        """A task that serves the connected socket `fd`, which it owns and
        registers with `reactor`, answering with `dispatcher`, under the
        parser limits (`max_body_bytes` among them), `enable_expect_continue` and
        `limits.max_requests` (0: no limit) of `config`. `fd` is made
        non-blocking: on macOS a send to a blocking socket waits for room
        even with MSG_DONTWAIT, and would hold the worker. Raises when
        `fd` cannot be made non-blocking, and with
        `RegistrationLimitError`'s message when the reactor's table is
        full; `fd` is closed in both cases."""
        set_nonblocking(fd.raw())
        _ = set_nosigpipe(fd.raw())
        var reg = reactor.register(fd.raw())
        var task = Self(
            _CONNECTION,
            Optional[Registration](reg^),
            Optional[OwnedFd](fd^),
            Optional[TaskListener](),
            Optional[Self.D](dispatcher^),
            config,
        )
        task._chunk = List[UInt8](length=READ_CHUNK_BYTES, fill=UInt8(0))
        return task^

    def step(mut self, mut io: StepIo) -> TaskStep[HttpTaskEnd]:
        if self._kind == _ACCEPT:
            return self._accept(io)
        return self._serve(io)

    # -- the acceptor ---------------------------------------------------------

    def _accept(mut self, mut io: StepIo) -> TaskStep[HttpTaskEnd]:
        var accepted = Slab[OwnedFd].with_capacity(ACCEPT_BATCH_MAX)
        var errno = Int32(0)
        ref reg = self._listener.value()._reg.value()
        while len(accepted) < ACCEPT_BATCH_MAX:
            var got = reg.try_accept(io)
            if got.kind() == IO_READY:
                accepted.append(OwnedFd(got.accepted_fd()))
                continue
            if got.kind() == IO_ERROR:
                errno = got.errno()
                break
            if len(accepted) > 0:
                break
            if got.kind() == IO_YIELD:
                return TaskStep[HttpTaskEnd].yielded()
            if reg.park_read(io, got):
                return TaskStep[HttpTaskEnd].parked()
        return TaskStep[HttpTaskEnd].done(
            HttpTaskEnd(self._listener.take(), accepted^, errno, 0)
        )

    # -- a connection ---------------------------------------------------------

    def _serve(mut self, mut io: StepIo) -> TaskStep[HttpTaskEnd]:
        while True:
            if self._out_off < len(self._out):
                var wrote = self._reg.value().try_write(
                    io, Span(self._out)[self._out_off :]
                )
                if wrote.kind() == IO_READY:
                    self._out_off += wrote.bytes()
                    continue
                if wrote.kind() == IO_YIELD:
                    return TaskStep[HttpTaskEnd].yielded()
                if wrote.kind() == IO_WOULD_BLOCK:
                    if self._reg.value().park_write(io, wrote):
                        return TaskStep[HttpTaskEnd].parked()
                    continue
                return self._end()
            self._out.clear()
            self._out_off = 0
            if self._closing:
                return self._end()
            if len(self._in) > 0 and self._answer() == _ANSWERED:
                continue
            # `_max_in` holds any request the parser takes, so a request
            # that is not whole always leaves room; a read of none would
            # end the connection as the peer's close does.
            var room = max(min(self._max_in - len(self._in), READ_CHUNK_BYTES), 0)
            var got = self._reg.value().try_read(io, Span(self._chunk)[:room])
            if got.kind() == IO_READY:
                if got.bytes() == 0:
                    return self._end()
                for i in range(got.bytes()):
                    self._in.append(self._chunk[i])
                continue
            if got.kind() == IO_YIELD:
                return TaskStep[HttpTaskEnd].yielded()
            if got.kind() == IO_WOULD_BLOCK:
                if self._reg.value().park_read(io, got):
                    return TaskStep[HttpTaskEnd].parked()
                continue
            return self._end()

    def _answer(mut self) -> UInt8:
        """Answer the first request in the buffer if it is whole, or refuse
        it: _ANSWERED with the bytes queued. _NEED_MORE when its head or
        body is not all read yet."""
        var head = parse_request_head(Span(self._in), self._limits)
        if head.err.is_need_more():
            return _NEED_MORE
        if not head.err.is_ok():
            self._refuse(head.err.status)
            return _ANSWERED
        if head.is_chunked:
            self._refuse(UInt16(501))
            return _ANSWERED
        if head.expects_continue and not self._expect_continue:
            self._refuse(UInt16(417))
            return _ANSWERED
        var body_len = max(head.content_length, 0)
        var end = head.headers_end_off + body_len
        if len(self._in) < end:
            if head.expects_continue and not self._continued:
                self._continued = True
                build_100_continue_bytes(self._out)
                return _ANSWERED
            return _NEED_MORE
        var req = HttpRequest()
        swap(req, head.request)
        for i in range(head.headers_end_off, end):
            req.body.append(self._in[i])
        var rest = List[UInt8](capacity=len(self._in) - end)
        for i in range(end, len(self._in)):
            rest.append(self._in[i])
        self._in = rest^
        self._continued = False
        var is_head = req.method.code == HTTP_METHOD_HEAD
        var resp: HttpResponse
        try:
            resp = self._dispatcher.value().dispatch(req^)
        except e:
            _ = e^
            self._refuse(UInt16(500))
            return _ANSWERED
        self._served += 1
        self._closing = head.connection_close or (
            self._max_requests > 0 and self._served >= self._max_requests
        )
        if self._closing:
            resp.headers[String("connection")] = String("close")
        # RFC 9110 §8.6: no Content-Length on a 1xx, 204 or 304 answer.
        var status = Int(resp.status)
        var has_no_length = status < 200 or status == 204 or status == 304
        if not has_no_length and not resp.wants_chunked() and not (
            String("content-length") in resp.headers
        ):
            resp.headers[String("content-length")] = String(len(resp.body))
        if is_head:
            serialize_response_head(resp, False, self._out)
        else:
            serialize_response(resp, self._out)
        return _ANSWERED

    def _refuse(mut self, status: UInt16):
        """Queue the static answer for `status`, which closes the
        connection, and drop what is left unread."""
        build_error_response_bytes(status, self._out)
        self._out_off = 0
        self._in.clear()
        self._closing = True

    def _end(mut self) -> TaskStep[HttpTaskEnd]:
        """Finish: the registration leaves the epoll set, then the socket
        closes, so the peer sees the end now, not when the task is freed."""
        self._reg = Optional[Registration]()
        self._fd = Optional[OwnedFd]()
        return TaskStep[HttpTaskEnd].done(
            HttpTaskEnd(Optional[TaskListener](), Slab[OwnedFd](), Int32(0), self._served)
        )

    def __deinit__(deinit self):
        # The registration first: it leaves the epoll set before the socket
        # it names closes.
        _ = self._reg^
        _ = self._fd^
        _ = self._listener^
