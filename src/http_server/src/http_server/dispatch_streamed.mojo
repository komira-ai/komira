# =============================================================================
# src/http_server/src/http_server/dispatch_streamed.mojo — handlers that pull the request body
# =============================================================================
#
# The dispatching rounds of dispatch.mojo read a request's whole body into
# `HttpRequest.body` before the handler runs, so `max_body_bytes` caps every
# body. A `StreamedRequestDispatcher` is called as soon as the request head
# is parsed instead: it gets the head in `req` (its `body` empty) and a
# `RequestBodyReader` (request_body.mojo) from which it pulls the body a
# buffer at a time. The server reads the body off the socket only when the
# handler pulls, so a body of any size passes through a handler that holds a
# fixed buffer, and the handler decides what to do from the head before a
# body byte is read (refuse it, or say where it goes).
#
# `serve_read_round_streamed` is the round, and `serve_one_iteration_streamed`
# drives it from an `HttpServer`'s reactor, as `serve_one_iteration_dispatch`
# drives the buffered round. They differ from the buffered round in these
# ways, and in the two answers listed after them, and in no other:
#   * `max_body_bytes` does not apply to the body (a Content-Length above it
#     is not refused with 413, a chunked body is not cut off); the handler,
#     which sees the Content-Length header, applies any cap it wants;
#   * a body the handler leaves unread, or reads only in part, ends the
#     connection: its answer says `connection: close`, and no byte of the
#     unread body is parsed as a request. The connection is closed with the
#     unread bytes still queued, as after the buffered round's 413: on TCP
#     the kernel then resets it, and a client still sending may see the
#     reset before it reads the answer (there is no lingering close);
#   * a body the client ends early, or that stalls past the idle wait, drops
#     the connection unanswered whatever the handler answered, as the
#     buffered round drops it; chunk framing that does not parse is answered
#     400;
#   * the bytes read after a body (a pipelined request) are served next, for
#     a chunked body too (the buffered round drops those).
# `Expect: 100-continue` is answered before the handler runs, as before. The
# round serves plaintext connections only, as the buffered round does.
#
# Two answers go beyond a buffered `HttpResponse`:
#   * a body read from a file (file_body.mojo): the handler makes the head
#     with `FileBody.answer` and hands the body over from `take_file_body`.
#     The round sends the head, then the file a piece at a time as the
#     socket takes it (`_send_file_body`); a socket that fills parks the
#     connection with the file still open, and the loop sends the rest as
#     the socket drains. A file that ends early or fails to read drops the
#     connection. No body goes with the answer to a HEAD request;
#   * `101 Switching Protocols` (upgrade.mojo): to a request that offers an
#     upgrade and whose body was read to its end, the round sends the 101
#     head, takes the connection off the reactor and the server's table,
#     and hands it to the handler's `upgraded`. A 101 to a request that
#     offers none, or before its body was read to its end, is a handler
#     fault: it is answered 500 instead. A 101 the socket cannot take whole
#     at once, behind a parked write, or whose write fails, closes the
#     connection, and `upgraded` is not called.
#
# ENCAPSULATION: the handler surface is value-typed — `HttpRequest` in
# (moved), `HttpResponse` out (moved), the reader and the reactor borrowed
# `mut` for the call, a `FileBody` and an `UpgradedConnection` moved. No
# pointer crosses it.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import INTEREST_READ, INTEREST_WRITE
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_write
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream

from http_core.codec.h1.limits import ParseLimits
from http_core.codec.h1.parser import (
    build_100_continue_bytes,
    build_error_response_bytes,
    parse_request_head,
)
from http_core.codec.response_framing import (
    response_may_be_chunked,
    serialize_response_framed,
)
from http_core.codec.types import (
    HTTP_METHOD_HEAD,
    HttpRequest,
    HttpResponse,
    serialize_response_head,
)
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.accept_loop import (
    close_and_remove,
    resume_pending_write,
)
from http_server.connection import (
    CONN_STATE_READING,
    CONN_STATE_WAITING_FOR_WRITABLE,
    ConnEntry,
    HEAD_READ_BLOCKED,
    REQ_BUF_BYTES,
    read_after_head_carry,
)
from http_server.dispatch import _write_after
from http_server.file_body import FileBody
from http_server.middleware.fault_report import (
    FAULT_CODE_TRANSPORT,
    WIRING_UNWIRED_UNKNOWN,
    observe_error_response,
    report_fault,
    trace_header_of,
)
from http_server.request_body import (
    RequestBodyReader,
    _BODY_ENDED,
    _BODY_MALFORMED,
)
from http_server.round_write import (
    HEAD_KEPT,
    _close_after_answer,
    _park_behind,
    _take_carry,
    _write_all_or_buffer,
    _write_last,
    carry_or_refuse_head,
)
from http_server.server import HttpServer
from http_server.upgrade import UpgradedConnection, _offers_upgrade


trait StreamedRequestDispatcher(Movable, Deinitable):
    """The handler surface of the streamed round: called with the request
    head as soon as it is parsed, it pulls the body from `body` itself.

    `req` carries the method, path, query and headers; `req.body` is empty.
    `body.read(buffer)` returns the body's next bytes, 0 at its end, and
    raises when the body cannot be read to its end. The handler answers with
    an `HttpResponse`; a raise is answered 500, as in the buffered rounds.
    Reading the body to its end keeps the connection open for the next
    request; leaving bytes unread closes it after the answer.

    `reactor` is the server's own reactor, as for `RequestDispatcher`.

    Two methods have defaults, for a handler whose answer is more than a
    buffered `HttpResponse`:
      * `take_file_body`, which the round calls right after each
        `dispatch_streamed` call: a handler that answered with a
        `FileBody`'s head returns that body here, and the round sends it
        after the head;
      * `upgraded`, which the round calls after it sent the handler's 101
        answer: it hands the handler the connection."""

    def dispatch_streamed[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        ...

    def take_file_body(mut self) -> Optional[FileBody]:
        """The body to send after the head `dispatch_streamed` just returned,
        read from a file (`FileBody.answer` made that head). Called once
        after each `dispatch_streamed` call, whether it returned or raised;
        a body taken with a raise, or with a 101, is dropped unsent. The
        default is none."""
        return None

    def upgraded(mut self, var conn: UpgradedConnection) raises:
        """The connection of the request `dispatch_streamed` just answered
        with `101`, after the 101 was sent: the handler now owns it, speaks
        the new protocol on it, and closes it by dropping it. Called right
        after that `dispatch_streamed`, before any other request is served.
        A raise drops the connection. The default drops it: a handler that
        answers 101 implements this."""
        pass


comptime _UPGRADE_REFUSED = (
    "the handler answered 101 to a request that offers no upgrade, or before"
    " its body was read to its end"
)


def _start_file_body(
    mut entry: ConnEntry,
    var head: List[UInt8],
    var file: FileBody,
    parked: Bool,
    mut bytes_sent: Int64,
) -> Int:
    """Send `head`, then `file`'s bytes after it (`_send_file_body`); behind
    a parked interim answer when `parked`, where both wait for the resume.
    0, 1 or -1, as `_write_after`."""
    entry._file = file^
    if parked:
        _park_behind(entry, head)
        return 1
    entry._pending_buf = head^
    entry._pending_len = len(entry._pending_buf)
    entry._pending_off = 0
    return _send_file_body(entry, bytes_sent)


def _send_file_body(mut entry: ConnEntry, mut bytes_sent: Int64) -> Int:
    """Write the entry's pending bytes, then its file body (`entry._file`) a
    piece at a time, until all of it is sent (0: the file is dropped and the
    entry reads again), the socket is full (1: the entry waits for
    writable, holding the unsent piece and the file), or a write or a read
    of the file fails (-1). One piece of the file is held at a time."""
    while True:
        while entry._pending_off < entry._pending_len:
            var unsent = Span[UInt8](entry._pending_buf)[
                entry._pending_off : entry._pending_len
            ]
            var wr = try_io_write(entry._fd, unsent)
            if wr.is_would_block():
                entry._state = CONN_STATE_WAITING_FOR_WRITABLE
                return 1
            if not wr.is_ready():
                return -1
            entry._pending_off += Int(wr.value())
            bytes_sent += wr.value()
        # `entry._file` is set: both callers check it.
        if entry._file.value().remaining() == 0:
            entry._file = None
            entry._pending_buf.clear()
            entry._pending_len = 0
            entry._pending_off = 0
            entry._state = CONN_STATE_READING
            return 0
        var piece: List[UInt8]
        try:
            piece = entry._file.value()._read_next()
        except:
            return -1
        entry._pending_buf = piece^
        entry._pending_len = len(entry._pending_buf)
        entry._pending_off = 0


def _hand_over[
    SD: StreamedRequestDispatcher,
    RT: Runtime,
](
    mut entry: ConnEntry,
    mut reactor: Reactor[RT.Sink],
    response: HttpResponse,
    var early: List[UInt8],
    parked: Bool,
    mut dispatcher: SD,
    mut reqs_handled: Int64,
    mut bytes_sent: Int64,
) -> Bool:
    """Send the 101 head of `response`, then take the connection off the
    reactor and give it, with `early` (the bytes read behind the request
    head), to `dispatcher.upgraded`. Returns False: the caller removes the
    entry, which no longer holds the descriptor. A 101 that cannot be
    written whole now, behind a parked write or at all, closes the
    connection instead, and `upgraded` is not called."""
    var head = List[UInt8]()
    serialize_response_head(response, False, head)
    if parked or _write_all_or_buffer(entry, head, bytes_sent) != 0:
        return False
    reqs_handled = reqs_handled + Int64(1)
    reactor._deregister_long_lived(entry._fd)
    var stream = TcpStream(entry._stream.release_fd())
    var conn = UpgradedConnection(stream^, early^)
    try:
        dispatcher.upgraded(conn^)
    except:
        # The connection went with the call and is closed; the 101 is sent,
        # so there is nobody to answer.
        pass
    return False


def serve_read_round_streamed[
    SD: StreamedRequestDispatcher,
    RT: Runtime,
](
    mut entry: ConnEntry,
    mut reactor: Reactor[RT.Sink],
    mut io_buf: Array[UInt8, REQ_BUF_BYTES],
    limits: ParseLimits,
    enable_expect_continue: Bool,
    body_idle_timeout_ms: Int,
    mut dispatcher: SD,
    mut reqs_handled: Int64,
    mut bytes_sent: Int64,
    trace_project: String,
) -> Bool:
    """One round of reads on a plaintext connection, each request handed to
    `dispatcher.dispatch_streamed` with its head and a reader of its body.

    `limits` bound the head as in the buffered round; its `max_body_bytes`
    does not apply. A body read waits at most `body_idle_timeout_ms` for each
    byte. A parked write ends the round, as in the buffered round: the bytes
    read after the request wait in `entry._carry`, or the resume closes the
    connection when the answer was its last.

    Returns True while the connection stays open, False when the caller
    should drop it."""
    var head_limits = limits
    head_limits.max_body_bytes = Int.MAX
    var carried = _take_carry(entry, io_buf)
    while True:
        var got = carried
        carried = 0
        if got == 0:
            got = read_after_head_carry(entry, io_buf)
            if got == HEAD_READ_BLOCKED:
                return True
            if got <= 0:
                return False

        var outcome = parse_request_head(
            Span[UInt8](io_buf)[0:got], head_limits
        )
        if outcome.err.is_need_more():
            var hk = carry_or_refuse_head(
                entry, Span[UInt8](io_buf)[0:got], bytes_sent
            )
            if hk == HEAD_KEPT:
                continue
            return hk == 1
        if not outcome.err.is_ok():
            var err_buf = List[UInt8]()
            build_error_response_bytes(outcome.err.status, err_buf)
            return _write_last(entry, err_buf, bytes_sent) == 1

        # A parked interim answer keeps its request: the answer queues
        # behind it.
        var parked = False
        if outcome.expects_continue:
            if not enable_expect_continue:
                var err_buf = List[UInt8]()
                build_error_response_bytes(UInt16(417), err_buf)
                return _write_last(entry, err_buf, bytes_sent) == 1
            var interim = List[UInt8]()
            build_100_continue_bytes(interim)
            var iw = _write_all_or_buffer(entry, interim, bytes_sent)
            if iw < 0:
                return False
            parked = iw == 1

        var req = HttpRequest()
        swap(req.method, outcome.request.method)
        swap(req.path, outcome.request.path)
        swap(req.query_string, outcome.request.query_string)
        swap(req.headers, outcome.request.headers)
        var req_http_minor = outcome.http_version_minor
        var req_is_head = req.method.code == HTTP_METHOD_HEAD
        var req_offers_upgrade = _offers_upgrade(req, req_http_minor)

        # The bytes read after the head: the body's start, and maybe what
        # follows the body.
        var seed = List[UInt8](capacity=got - outcome.headers_end_off)
        for i in range(outcome.headers_end_off, got):
            seed.append(io_buf[i])
        var body: RequestBodyReader
        if outcome.is_chunked:
            body = RequestBodyReader._chunked(
                entry._fd, seed^, head_limits, body_idle_timeout_ms
            )
        else:
            # A request with no Content-Length (-1) has no body.
            body = RequestBodyReader._with_length(
                entry._fd, seed^, outcome.content_length, body_idle_timeout_ms
            )

        var fault_method = req.method.name()
        var fault_path = String(req.path)
        var fault_trace = trace_header_of(req)
        var response: HttpResponse
        var reported_as_fault = False
        try:
            response = dispatcher.dispatch_streamed[RT](reactor, req^, body)
        except e:
            reported_as_fault = True
            response = HttpResponse(status=Int32(500))
            # A raise out of a failed body read is the client's doing, and
            # its connection is dropped below; any other raise is a fault.
            if body._failure() <= _BODY_ENDED:
                response = report_fault(
                    e,
                    Int32(500),
                    FAULT_CODE_TRANSPORT,
                    fault_method,
                    fault_path,
                    String("Internal Server Error"),
                    WIRING_UNWIRED_UNKNOWN,
                    fault_trace,
                    trace_project,
                )
        # Taken whatever the handler did, so a body it kept never goes out
        # with another request's answer; a fault's answer sends none.
        var file = dispatcher.take_file_body()
        if reported_as_fault:
            file = None

        var state = body._failure()
        if state > _BODY_ENDED:
            if state != _BODY_MALFORMED:
                # Cut short or stalled: nobody is left to answer.
                return False
            var cerr_buf = List[UInt8]()
            build_error_response_bytes(UInt16(400), cerr_buf)
            entry._keep_alive = False
            return _write_after(entry, cerr_buf, parked, bytes_sent) == 1
        if response.status == Int32(101):
            if req_offers_upgrade and state == _BODY_ENDED:
                return _hand_over[SD, RT](
                    entry,
                    reactor,
                    response,
                    body._take_leftover(),
                    parked,
                    dispatcher,
                    reqs_handled,
                    bytes_sent,
                )
            response = report_fault(
                Error(_UPGRADE_REFUSED),
                Int32(500),
                FAULT_CODE_TRANSPORT,
                fault_method,
                fault_path,
                String("Internal Server Error"),
                WIRING_UNWIRED_UNKNOWN,
                fault_trace,
                trace_project,
            )
            reported_as_fault = True
            file = None
        if not reported_as_fault:
            observe_error_response(
                response, fault_method, fault_path, fault_trace, trace_project
            )
        var close = outcome.connection_close
        if state != _BODY_ENDED:
            # The rest of the body is still on the wire.
            response.headers[String("connection")] = String("close")
            close = True
        if _close_after_answer(entry, response):
            close = True
        if req_is_head:
            file = None

        var resp_list = List[UInt8]()
        serialize_response_framed(
            response,
            response_may_be_chunked(response.status, req_http_minor, req_is_head)
            and not file,
            resp_list,
        )
        var rw: Int
        if file:
            rw = _start_file_body(
                entry, resp_list^, file.take(), parked, bytes_sent
            )
        else:
            rw = _write_after(entry, resp_list, parked, bytes_sent)
        if rw < 0:
            return False
        reqs_handled = reqs_handled + Int64(1)
        if close:
            # A parked last answer has the resume close the connection.
            entry._keep_alive = False
            return rw == 1
        var leftover = body._take_leftover()
        if rw == 1:
            entry._carry = leftover^
            return True
        # The next request starts with the bytes read after this body;
        # fewer than a receive buffer (`RequestBodyReader._take_leftover`).
        for i in range(len(leftover)):
            io_buf[i] = leftover[i]
        carried = len(leftover)


def serve_one_iteration_streamed[
    SD: StreamedRequestDispatcher,
    RT: Runtime,
](
    mut server: HttpServer[NoopGrpcDispatch],
    mut dispatcher: SD,
    timeout_us: Int32,
    body_idle_timeout_ms: Int,
) raises -> Int:
    """Drive one poll of `server`'s reactor, as
    `HttpServer.serve_one_iteration_dispatch` does, with each request handed
    to `dispatcher.dispatch_streamed` (`serve_read_round_streamed`). A body
    read waits at most `body_idle_timeout_ms` for each byte.

    The server's `max_body_bytes` does not apply to bodies; its other limits
    and `enable_expect_continue` do. Serve a plaintext server (TCP, or a
    `UnixSocketHttpServer`'s). Returns the number of events the poll
    reported.

    The server's connection limits apply (`HttpServerConfig.limits`), at
    the end of the poll as in the other loops.

    Raises when the reactor fails: the poll, the registration of an accepted
    connection, or a change of a connection's interest. The buffered loop
    swallows those failures and goes on; this loop names them to its caller
    and serves the rest of the poll's events on the next call."""
    comptime assert (RT.Sink == NoopSink), (
        "serve_one_iteration_streamed[SD, RT]: RT.Sink must be NoopSink"
        " (the HttpServer pins Reactor[NoopSink])."
    )
    var completions = server._reactor.poll_completions(timeout_us)
    var n_events = len(completions)
    for i in range(n_events):
        var ev_fd = Int32(completions[i].op_id)
        if ev_fd == server._listen_fd:
            server._accept_new()
            continue
        var maybe_idx = server._fd_to_idx.find(Int(ev_fd))
        if not maybe_idx:
            # Not a connection of this server: nothing to serve.
            continue
        var idx = maybe_idx.value()
        if server._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
            if server._conns[idx]._file:
                # A file body: the rest of its piece, then its next pieces.
                var sent = _send_file_body(
                    server._conns[idx], server._bytes_sent
                )
                if sent == 1:
                    continue
                if sent < 0 or not server._conns[idx]._keep_alive:
                    close_and_remove(server._conns, server._fd_to_idx, idx)
                    continue
            elif not resume_pending_write(
                server._conns[idx], server._bytes_sent
            ):
                if server._conns[idx]._pending_len < 0:
                    close_and_remove(server._conns, server._fd_to_idx, idx)
                continue
        var keep_alive = serve_read_round_streamed[SD, RT](
            server._conns[idx],
            rebind[Reactor[RT.Sink]](server._reactor),
            server._io_buf,
            server._config.to_parse_limits(),
            server._config.enable_expect_continue,
            body_idle_timeout_ms,
            dispatcher,
            server._reqs_handled,
            server._bytes_sent,
            server._config.trace_project,
        )
        if not keep_alive:
            close_and_remove(server._conns, server._fd_to_idx, idx)
            continue
        var want = INTEREST_READ
        if server._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
            want = INTEREST_WRITE
        if server._reactor.interest_set(server._conns[idx]._reg) != want:
            server._reactor.modify(server._conns[idx]._reg, want)
    server._after_events(completions)
    return n_events
