# async_rt

komira's async substrate: per-core workers, each owning an I/O reactor
(epoll on Linux, kqueue on macOS), a fork-join dispatcher, and the pieces
async code is built from, in one package:

- `channel`: bounded MPSC (Vyukov ring, power-of-two capacity), SPSC,
  oneshot and broadcast channels. For MPSC, SPSC and oneshot, `try_send`
  returns a status (`TRY_SEND_OK`, `TRY_SEND_FULL`, `TRY_SEND_CLOSED`;
  oneshot's `send` returns `SEND_OK` or `SEND_CLOSED`) instead of
  blocking, `try_recv` an outcome (`TRY_RECV_OK`, `TRY_RECV_EMPTY`,
  `TRY_RECV_CLOSED`), and a value is moved, never copied. Broadcast is
  different: `T` must be `Copyable & ImplicitlyCopyable`, every subscriber
  receives its own copy, and `send` never fails (it returns the live
  subscriber count) because it overwrites the oldest slot of a full ring.
  A subscriber's `try_recv` returns a `BroadcastRecvOutcome` whose status is
  `BCAST_RECV_OK`, `BCAST_RECV_EMPTY`, `BCAST_RECV_CLOSED` or
  `BCAST_RECV_LAGGED`; LAGGED means the subscriber fell more than a ring's
  capacity behind and lost values, and its cursor jumps to the oldest value
  still held. MPSC's receiver also has one blocking call, `recv_until`,
  which waits for a value until a time limit read from a `Clock`.
- `cancellation`: `CancellationToken` (re-exported from
  `async_api.token`, where it is defined; both import paths name the
  same type), a tree of tokens where cancelling a parent cancels every child
  (never the reverse); a token cancelled twice keeps its first reason, and a
  token reports the reason of the outermost cancelled token on its chain;
  `ExecutionBudget`.
- `sync`: `AsyncMutex`, `AsyncRwLock`, `Semaphore`, `Notify`.
- `runtime.udp_socket`: `UdpSocket`, an IPv4 UDP socket bound as libc's
  `udp_bind` binds it (a named port shared, broadcast, one interface), whose
  send and receive park on a reactor while they would block.
- `reactor`, `ops` (`IoOp`, the `WakerSink` trait), `timer` (a hierarchical
  timer wheel; `SleepWheel`, whose `WheelSleeper` is retry's `Sleeper` on
  it), `spawner` (fork-join spawning, join handles, task scopes), `stream`
  (a `Stream[T]` trait and adapters), `morsel` (`MorselPool`) and `runtime`
  (`PerCoreAsyncRuntime`, `Worker`, `TcpListener` and `TcpStream` over IPv4
  and IPv6, `UnixListener` and `UnixStream`, `submit_blocking` for blocking
  work on the fixed I/O lane, `FixedLane` for named lanes of fixed threads
  outside a runtime, and `NamedThread`).
- `work_stealing`: `WorkStealingRuntime`, unpinned workers that steal work,
  for a service that shares its host
  ([design](https://github.com/komira-ai/komira/blob/main/docs/design/work_stealing_runtime.md)); its tasks
  (`StealableTask`, `TaskRef`, `Notified`, `HandlerTask` for a `SuspendableHandler`),
  queues (`LocalQueue`, `Stealer`, `GlobalQueue`) and `WorkStealingMetrics`.
- `errors`: `IoError`, `AsyncError`, `CancelledError`, `TimeoutError`,
  `ChannelClosed`.

There is no facade: import from the sub-modules
(`async_rt.channel.mpsc`, `async_rt.cancellation.token`, and so on).
Closing one clone of an MPSC sender closes the channel for the receiver;
there is no close-on-last-drop.

## Examples

A bounded MPSC channel with two producers:

```mojo module
from std.testing import assert_equal
from async_rt.channel.mpsc import channel as mpsc_channel
from async_rt.channel.spsc import TRY_RECV_CLOSED, TRY_RECV_EMPTY, TRY_RECV_OK
from async_rt.channel.spsc import TRY_SEND_FULL, TRY_SEND_OK


def main() raises:
    var pair = mpsc_channel[String](capacity=UInt(2))
    var tx_a = pair.take_sender()
    var tx_b = tx_a.clone()
    var rx = pair.take_receiver()

    assert_equal(tx_a.try_send("from a"), TRY_SEND_OK)
    assert_equal(tx_b.try_send("from b"), TRY_SEND_OK)
    assert_equal(tx_a.try_send("one too many"), TRY_SEND_FULL)  # never blocks

    var first = rx.try_recv()
    assert_equal(first.status, TRY_RECV_OK)
    assert_equal(first.take_value(), "from a")
    var second = rx.try_recv()
    assert_equal(second.take_value(), "from b")
    assert_equal(rx.try_recv().status, TRY_RECV_EMPTY)

    tx_a.close()
    assert_equal(rx.try_recv().status, TRY_RECV_CLOSED)
```

A capacity that is not a power of two is refused:

```mojo module
from std.testing import assert_equal
from async_rt.channel.mpsc import channel as mpsc_channel


def main() raises:
    var message = String()
    try:
        _ = mpsc_channel[Int](capacity=UInt(3))
    except e:
        message = String(e)
    assert_equal(message, "MpscChannel: capacity must be a power of 2")
```

A oneshot channel carries one value:

```mojo module
from std.testing import assert_equal
from async_rt.channel.oneshot import SEND_OK, channel as oneshot_channel
from async_rt.channel.spsc import TRY_RECV_OK


def main() raises:
    var pair = oneshot_channel[Int]()
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    assert_equal(tx^.send(55), SEND_OK)  # `send` consumes the sender
    var got = rx.try_recv()
    assert_equal(got.status, TRY_RECV_OK)
    assert_equal(got.value(), 55)
```

Cancellation flows down a token tree, never up; the outermost reason is the
one every descendant reports:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from async_rt.cancellation.token import CancellationToken


def main() raises:
    var query = CancellationToken.new()
    var scan = query.child()
    var other = query.child()

    other.cancel("limit reached")
    assert_true(other.is_cancelled())
    assert_false(query.is_cancelled())  # a child does not cancel its parent
    assert_equal(other.reason(), "limit reached")

    query.cancel("client went away")
    query.cancel("second reason")
    assert_true(scan.is_cancelled())
    assert_equal(scan.reason(), "client went away")
    assert_equal(other.reason(), "client went away")  # the outermost reason
```

A serve loop's process setup, through this package's C
(`reactor/graceful_shutdown.mojo` over its signal shim): a write to a peer
that went away returns `EPIPE` instead of ending the process, and the drain
flag stays clear until a SIGTERM or SIGINT arrives:

```mojo module
from std.testing import assert_false, assert_true
from async_rt.reactor.graceful_shutdown import ignore_sigpipe, shutdown_requested


def main() raises:
    assert_true(ignore_sigpipe())
    assert_false(shutdown_requested())
```

Waiting for a socket to have something to read, through this package's C
(`reactor/socket_setup.mojo` over its poll shim): a zero timeout answers at
once, a negative one waits without limit. `socket_unsent_bytes` reads how many
sent bytes the peer has not taken yet (0 once they reached its socket):

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import try_send
from async_rt.reactor.socket_setup import (
    close_fd,
    shutdown_write,
    socket_unsent_bytes,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_loopback[NoopSink](reactor, listener.local_port())
    var server = listener.accept[NoopSink](reactor)
    var server_fd = server.release_fd()
    var client_fd = client.release_fd()
    _ = rt^

    assert_false(wait_readable(server_fd, Int32(-1), 0))  # nothing sent yet
    assert_equal(socket_unsent_bytes(client_fd), 0)
    var byte = List[UInt8](length=1, fill=UInt8(120))
    _ = try_send(client_fd, Span(byte))
    assert_true(wait_readable(server_fd, Int32(-1), -1))  # the byte arrived
    # shutdown_write ends what one end sends (SHUT_WR, from <sys/socket.h>),
    # and the other end reads an end of stream:
    assert_false(wait_readable(client_fd, Int32(-1), 0))
    shutdown_write(server_fd)
    assert_true(wait_readable(client_fd, Int32(-1), -1))
    close_fd(server_fd)
    close_fd(client_fd)
```

IPv6 TCP (`runtime/tcp_stream.mojo` over `reactor/socket_setup.mojo`): an
address is its 16 bytes in network order (`inet6_loopback()` is `::1`);
`TcpListener.bind_v6` and `TcpStream.connect_v6` are `bind` and `connect` on
an AF_INET6 socket, with the same deadline and errors. `sockaddr_in6_bytes`
lays out the `sockaddr_in6` they pass, and `socket_tcp6_nonblocking` and
`bind_inet6` are the steps of `bind_v6`:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_setup import (
    bind_inet6,
    close_fd,
    getsockname_port,
    inet6_loopback,
    sockaddr_in6_bytes,
    socket_tcp6_nonblocking,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream


def main() raises:
    var sa = sockaddr_in6_bytes(inet6_loopback(), UInt16(443))
    assert_equal(Int(sa[3]), 0xBB)  # the port, network order
    assert_equal(Int(sa[23]), 1)  # the last address byte of ::1

    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_v6(inet6_loopback(), port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_v6[NoopSink](reactor, inet6_loopback(), listener.local_port())
    var server = listener.accept[NoopSink](reactor)
    _ = server^
    _ = client^
    _ = listener^
    _ = rt^

    var fd = socket_tcp6_nonblocking()
    bind_inet6(fd, inet6_loopback(), UInt16(0))
    assert_true(getsockname_port(fd) > UInt16(0))
    close_fd(fd)
```

Reading the errno of a retried non-blocking connect by the platform's own
values, through this package's C (`reactor/socket_io.mojo` over `<errno.h>`):
`errno_is_connection_refused` (ECONNREFUSED), `errno_is_connected` (EISCONN:
an earlier connect of the socket has ended; on macOS also when it failed, so
its result is then `get_so_error`, 0 when connected) and
`errno_is_already_connecting` (EALREADY: an earlier connect is still under
way). An errno that is none of these, such as the one `try_io_connect` gives a
descriptor that is not open, matches none of them:

```mojo module
from std.testing import assert_false, assert_true
from async_rt.reactor.socket_io import (
    errno_is_already_connecting,
    errno_is_connected,
    errno_is_connection_refused,
    try_io_connect,
)
from async_rt.reactor.socket_setup import inet_loopback_be, sockaddr_in_bytes


def main() raises:
    var addr = sockaddr_in_bytes(inet_loopback_be(), UInt16(9))
    var r = try_io_connect(Int32(-1), Span[UInt8](addr))
    assert_true(r.is_error())
    var err = Int32(Int(r.value()))
    assert_false(errno_is_connection_refused(err))
    assert_false(errno_is_connected(err))
    assert_false(errno_is_already_connecting(err))
```

AF_UNIX streams on the reactor (`runtime/unix_stream.mojo`, over
`libc.unix_socket`): a frame carries bytes and, at most, one descriptor; a
send, receive or accept that would block parks on the reactor:

```mojo module
from std.testing import assert_equal, assert_true
from libc.unix_socket import unix_socketpair
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.unix_stream import UnixStream


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var passed = unix_socketpair()  # any open descriptor can ride along

    var data = List[UInt8](length=3, fill=UInt8(7))
    assert_equal(a.send(reactor, Span(data), passed.first.raw()), 3)
    var buf = List[UInt8](length=8, fill=0)
    var frame = b.recv(reactor, Span(buf))
    assert_equal(frame.byte_count, 3)
    assert_true(frame.descriptor.__bool__())  # a new descriptor, same socket
    _ = passed^
    _ = a^
    _ = b^
```

IPv4 UDP sockets on the reactor (`runtime/udp_socket.mojo`, over
`libc.udp_socket`): a socket is bound to an address and port, with
`broadcast` and to one `interface` when the caller asks; a receive names the
datagram's sender, and one that finds nothing parks on the reactor:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from libc.udp_socket import Ipv4Address, UdpEndpoint
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.udp_socket import UdpSocket

var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var server = UdpSocket.bind(UdpEndpoint(Ipv4Address.LOOPBACK, 0), broadcast=True)
var client = UdpSocket.bind(UdpEndpoint(Ipv4Address.LOOPBACK, 0))

var request = List[UInt8](length=4, fill=UInt8(1))
assert_equal(client.send_to(reactor, Span(request), server.local()), 4)
var buf = List[UInt8](length=16, fill=0)
var got = server.recv_from(reactor, Span(buf))
assert_equal(got.byte_count, 4)
assert_true(got.sender == client.local())  # where the reply goes
_ = server^
_ = client^
```

Blocking work on the fixed I/O lane (`runtime/io_lane.mojo`):
`attach_io_workers(n)` makes exactly `n` I/O threads, each with a bounded
queue of 1024 tasks, and `submit_blocking` returns at once with a ticket for
the result, or the work handed back when every queue is full ("full") or
there is no I/O worker ("no lane"):

```mojo module
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.io_lane import (
    IO_SUBMIT_NO_LANE,
    IO_SUBMIT_OK,
    IoWork,
    submit_blocking,
)
from async_rt.runtime.runtime import (
    PLACEMENT_FIXED,
    PerCoreAsyncRuntime,
)


struct Stat(IoWork):
    var path: String
    var size: Int

    def __init__(out self, path: String):
        self.path = path
        self.size = -1

    def run(mut self) raises:
        self.size = self.path.byte_length()  # a blocking call (`stat`, `pread`) goes here


def sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def main() raises:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, sink, BACKEND_MOCK)
    rt.attach_io_workers(2, sink, BACKEND_MOCK)  # the lane: two threads, fixed
    rt.start()
    var sub = submit_blocking(rt.dispatcher(), Stat("cells/00ab"))
    assert_equal(sub.status, IO_SUBMIT_OK)
    var done = sub.take_ticket().wait()  # parks until an I/O thread ran it
    assert_equal(done.size, 10)
    rt.shutdown()

    var bare = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    bare.attach_workers(1, sink, BACKEND_MOCK)  # no I/O lane
    bare.start()
    var refused = submit_blocking(bare.dispatcher(), Stat("cells/00ab"))
    assert_equal(refused.status, IO_SUBMIT_NO_LANE)
    var back = refused.take_work()  # the work comes back, not run
    assert_equal(back.size, -1)
    bare.shutdown()
```

retry's `Sleeper` on the timer wheel (`timer/wheel_sleeper.mojo`): a
`SleepWheel` reads the time from the `Clock` it is given and holds a fixed
number of sleepers. A sleeper parks its thread until the wheel fires its
timer; with a `ManualClock` that happens only when the clock reaches the
deadline and someone calls `fire_due` (with `MonotonicClock` the parked
sleeper moves the wheel itself):

```mojo module
from std.testing import assert_equal
from clock.seam import ManualClock
from async_rt.timer.wheel_sleeper import SleepWheel


def main() raises:
    var clock = ManualClock()
    var wheel = SleepWheel[ManualClock](clock.copy(), sleepers=1)
    var sleeper = wheel.sleeper()
    sleeper.sleep_ms(0)  # a zero wait returns at once
    var refused = String()
    try:
        _ = wheel.sleeper()
    except e:
        refused = String(e)
    assert_equal(refused, "SleepWheel: all 1 sleepers are in use")
    clock.advance_ns(UInt64(5_000_000))
    assert_equal(wheel.fire_due(), 0)  # nothing was scheduled
    assert_equal(wheel.pending(), 0)
    _ = sleeper^
```

A receive with a time limit (`channel/mpsc.mojo`): `recv_until(clock,
deadline_ns)` returns a value as soon as one is in the ring, "closed" once the
sender closed and the ring is empty, and "empty" when `clock` reached the limit
first. A send or a close ends the wait; on a `ManualClock` the machine's time
passing never does, only the clock reaching the limit:

```mojo module
from std.testing import assert_equal
from clock import ManualClock
from async_rt.channel.mpsc import channel as mpsc_channel
from async_rt.channel.spsc import TRY_RECV_EMPTY, TRY_RECV_OK


def main() raises:
    var pair = mpsc_channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    var clock = ManualClock(start_ns=UInt64(1_000))
    assert_equal(rx.recv_until(clock, UInt64(1_000)).status, TRY_RECV_EMPTY)  # the limit has come
    _ = tx.try_send(5)
    var got = rx.recv_until(clock, UInt64(2_000))  # a value is there: at once
    assert_equal(got.status, TRY_RECV_OK)
    assert_equal(got.take_value(), 5)
```

A long-lived thread with a name (`runtime/named_thread.mojo`): `NamedThread`
starts one thread that runs its body's `run` once, under a name of at most 15
bytes that the system reports for it (`current_thread_name`). `join` waits for
`run` to return and hands the body back, or raises what `run` raised; a handle
dropped without `join` leaves its thread running to its end:

```mojo module
from std.testing import assert_equal

from async_rt.runtime.named_thread import (
    NamedThread,
    ThreadBody,
    current_thread_name,
)


struct Lifecycle(ThreadBody):
    var steps: Int
    var ran_on: String

    def __init__(out self):
        self.steps = 0
        self.ran_on = String()

    def run(mut self) raises:
        self.ran_on = current_thread_name()
        for _ in range(3):
            self.steps += 1  # one order or step of the worker


def main() raises:
    var worker = NamedThread[Lifecycle]("js-lifecycle", Lifecycle())
    assert_equal(worker.name(), "js-lifecycle")
    var body = worker.join()  # waits until `run` returned
    assert_equal(body.steps, 3)
    assert_equal(body.ran_on, "js-lifecycle")
```

Named lanes of fixed threads (`runtime/fixed_lane.mojo`), one per kind of call,
so a call that hangs in one lane never delays another: `FixedLane(name,
threads, queue_capacity)` starts exactly `threads` threads named `name`, with
one bounded queue (a power of two), and never adds one. `submit(work,
deadline_ns)` returns at once with a `LaneCall`, or the work handed back when
the queue is full. The deadline is on the caller's own clock: `poll(now_ns)`
answers `LANE_ANSWERED`, `LANE_FAILED` (`run` raised), `LANE_LATE` (no answer
by the deadline) or `LANE_WAITING`, and `wait(clock)` waits until one of the
first three:

```mojo module
from std.testing import assert_equal

from clock import MonotonicClock
from async_rt.runtime.fixed_lane import (
    FixedLane,
    LANE_ANSWERED,
    LANE_SUBMIT_OK,
)
from async_rt.runtime.io_lane import IoWork


struct Lookup(IoWork):
    var path: String
    var size: Int

    def __init__(out self, path: String):
        self.path = path
        self.size = -1

    def run(mut self) raises:
        self.size = self.path.byte_length()  # a call that may block (`stat`) goes here


def main() raises:
    var lookups = FixedLane[Lookup]("js-lookups", threads=80, queue_capacity=128)
    assert_equal(lookups.thread_count(), 80)
    var sub = lookups.submit(Lookup("jobs/7/root"), deadline_ns=UInt64.MAX)
    assert_equal(sub.status, LANE_SUBMIT_OK)
    var call = sub.take_call()
    assert_equal(call.deadline_ns(), UInt64.MAX)  # the deadline given to submit
    assert_equal(call.wait(MonotonicClock()), LANE_ANSWERED)
    assert_equal(call.take_work().size, 11)
    assert_equal(call.poll(UInt64(0)), LANE_ANSWERED)  # an answer stays an answer
    assert_equal(lookups.thread_count(), 80)  # still the threads it started with
```

One flag per signal (`reactor/graceful_shutdown.mojo` over its signal shim):
SIGTERM, SIGINT and SIGHUP each set a flag of their own, which never clears.
`shutdown_requested` is still SIGTERM or SIGINT. SIGHUP is caught only once
`install_sighup_handler` ran; until then it ends the process:

```mojo module
from std.testing import assert_false, assert_true
from async_rt.reactor.graceful_shutdown import (
    install_sighup_handler,
    sighup_received,
    sigint_received,
    sigterm_received,
)


def main() raises:
    assert_true(install_sighup_handler())
    assert_false(sighup_received())  # no hangup yet
    assert_false(sigint_received())
    assert_false(sigterm_received())
```

A work-stealing task, run by hand: a wake hands back the queue reference
(`Notified`) only when the task was idle, and a run of it returns the
reference again when the task must go back on a queue:

```mojo module
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskRef,
    TaskStep,
)

struct Countdown(StealableTask):
    comptime Output = String
    var left: Int

    def __init__(out self, left: Int):
        self.left = left

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        self.left -= 1
        if self.left > 0:
            return TaskStep[String].yielded()
        return TaskStep[String].done(String("lift-off"))


def main() raises:
    var task = TaskRef[Countdown].new(Countdown(2))
    var queued = task.wake()
    assert_true(Bool(queued))
    assert_false(Bool(task.wake()))  # already queued: no second reference
    var again = queued.take().run()  # yields: back on the queue
    assert_true(task.state().is_notified())
    assert_false(Bool(again.take().run()))  # done: off every queue
    assert_true(task.state().is_complete())
    var finished = task.take_outcome()  # given once, to one holder
    var outcome = finished.take()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), "lift-off")
```

The queues of a work-stealing worker, filled and emptied by hand. A push
never fails: the LIFO slot hands its task on to the ring, and a full ring
hands half of itself to the global queue. A steal takes the older half of
another worker's ring and never its LIFO slot:

```mojo module
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)
from async_rt.work_stealing.global_queue import GlobalQueue
from async_rt.work_stealing.local_queue import (
    LOCAL_RING_CAPACITY,
    LocalQueue,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    Notified,
    StealableTask,
    TaskRef,
    TaskStep,
)

struct Job(StealableTask):
    comptime Output = Int
    var n: Int

    def __init__(out self, n: Int):
        self.n = n

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        return TaskStep[Int].done(self.n)


def queued(n: Int) -> Notified[Job]:
    var task = TaskRef[Job].new(Job(n))
    var woken = task.wake()
    return woken.take()


def main() raises:
    var global_q = GlobalQueue[Job]()  # clone() gives each thread a handle
    var mine = LocalQueue[Job]()
    for n in range(4):
        mine.push_back(queued(n), global_q)  # the back of my ring
    assert_false(mine.push_lifo(queued(4), global_q))  # the slot was empty
    assert_equal(mine.len(), 4)  # the LIFO slot is not in the ring
    assert_equal(mine.remaining_slots(), LOCAL_RING_CAPACITY - 4)

    var theirs = LocalQueue[Job]()  # another worker's queues
    var stealer = mine.stealer()  # a handle for the other worker
    var stolen = stealer.steal_into(theirs)  # half: tasks 0 and 1
    assert_equal(theirs.len(), 1)  # task 1 runs now, task 0 waits
    assert_equal(stealer.len(), 2)  # tasks 2 and 3 are left
    var waiting = theirs.pop()  # task 0, from the front of their ring
    assert_false(Bool(waiting.take().run()))  # done: off every queue

    var outside = global_q.clone()  # the handle of a thread outside
    outside.push(queued(5))  # a wake from outside a worker
    outside.push(queued(6))
    var first = global_q.pop()  # task 5: the queue is FIFO
    assert_false(Bool(first.take().run()))
    var pulled = mine.pull_from(global_q, 8)  # task 6; at most 8 at once
    assert_equal(global_q.len(), 0)
    assert_false(Bool(pulled.take().run()))
    assert_false(Bool(stolen.take().run()))
    var next = mine.pop_lifo()  # task 4
    assert_false(Bool(next.take().run()))
```

A runtime is never started on a thread that drives one. A thread that drives
a runtime marks itself with `mark_thread_drives_runtime()` (the workers of
`WorkStealingRuntime` do; `PerCoreAsyncRuntime`'s do not yet, because an engine
scan of S3 objects still builds a `BlockingRuntime` on a worker); on a marked
thread, building a `BlockingRuntime` or calling `block_on` raises
`NestedRuntimeError` instead of blocking the worker and every task queued behind
it.
`refuse_nested_runtime(call)` is the check itself. A program's thread starts
unmarked and keeps a mark until it ends, so this example marks its own thread
last:

```mojo module
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)
from async_rt.runtime.nested_runtime import (
    mark_thread_drives_runtime,
    refuse_nested_runtime,
    thread_drives_runtime,
)


def attempt(call: String) -> String:
    """`returned`, or the text of the NestedRuntimeError it raised."""
    try:
        refuse_nested_runtime(call)
    except e:
        return String(e)
    return String("returned")


def main() raises:
    assert_false(thread_drives_runtime())
    assert_equal(attempt("BlockingRuntime"), "returned")  # no runtime here
    mark_thread_drives_runtime()  # the mark a worker is meant to set
    assert_true(thread_drives_runtime())
    var expected = String("NestedRuntimeError: block_on: ")
    expected += "cannot start a runtime on a thread that drives one"
    assert_equal(attempt("block_on"), expected)
```

A `WorkStealingRuntime` runs tasks of one body type on its workers. A spawn
past `max_tasks` live tasks raises `TaskLimitError` at once; a join waits, on
a thread outside the runtime, for the task's outcome. Shutting the runtime
down (or dropping it) ends every task that has not finished CANCELLED:

```mojo module
from std.testing import assert_equal
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    StealableTask,
    TaskStep,
)

struct Job(StealableTask):
    comptime Output = Int
    var n: Int

    def __init__(out self, n: Int):
        self.n = n

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        if self.n < 0:
            return TaskStep[Int].parked()  # nothing wakes it in this example
        if self.n > 0:
            self.n -= 1
            return TaskStep[Int].yielded()  # any worker may run the next step
        return TaskStep[Int].done(42)


def main() raises:
    var rt = WorkStealingRuntime[Job](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=8, max_tasks=2, worker_threads=Optional[Int](2)
        )
    )
    var quick = rt.spawn(Job(3))
    var answer = quick^.join()
    assert_equal(answer.take_value(), 42)
    var stuck = rt.spawn(Job(-1))
    var also_stuck = rt.spawn(Job(-1))
    var refused = String()
    try:
        _ = rt.spawn(Job(0))
    except e:
        refused = String(e)
    assert_equal(
        refused, "work-stealing runtime: task limit reached (max_tasks=2)"
    )
    assert_equal(rt.metrics().live_tasks, 2)
    rt.signal_shutdown_all()  # dropping `rt` does the same
    assert_equal(stuck^.join().kind(), OUTCOME_CANCELLED)
    assert_equal(also_stuck^.join().kind(), OUTCOME_CANCELLED)
```

The runtime conforms to `Runtime`: `worker_count` is fixed at start,
`poll_completions` polls the shared reactor once if no worker holds its
driver (with nothing registered it finds no event), and the timer calls move
and read the runtime's one timer wheel, which never moves back. `is_finished` asks whether
a join would return at once. `metrics()` gives each worker a histogram of how
long its tasks waited on a queue, bucketed by `ready_wait_bucket`:

```mojo module
from std.testing import assert_equal, assert_false
from async_rt.work_stealing.metrics import READY_WAIT_BUCKETS, ready_wait_bucket
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    StealableTask,
    TaskStep,
)

struct Wait(StealableTask):
    comptime Output = Int
    var id: Int

    def __init__(out self, id: Int):
        self.id = id

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        return TaskStep[Int].parked()  # nothing wakes it in this example


def main() raises:
    var rt = WorkStealingRuntime[Wait](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=8, max_tasks=4, worker_threads=Optional[Int](3)
        )
    )
    assert_equal(rt.worker_count(), 3)
    assert_equal(rt.poll_completions(0, Int32(0)), 0)  # nothing registered
    var start = rt.timer_now_ns(0)  # the time the runtime started
    rt.timer_advance(0, start + Int64(1000))
    assert_equal(rt.timer_now_ns(0), start + Int64(1000))

    var waiting = rt.spawn(Wait(1))
    assert_false(waiting.is_finished())

    # A wait of 1000 ns lands in bucket 9 (512 to 1023 ns).
    assert_equal(ready_wait_bucket(UInt64(1000)), 9)
    var m = rt.metrics()
    assert_equal(len(m.workers), 3)
    assert_equal(len(m.workers[0].ready_wait_ns), READY_WAIT_BUCKETS)

    rt.signal_shutdown_all()
    assert_equal(waiting^.join().kind(), OUTCOME_CANCELLED)
```

A work-stealing task does I/O through the runtime's shared reactor. A
`Registration` (from `rt.reactor().register(fd)`) owns one descriptor's
entry in the reactor's registration table; the task tries the read, and on
EAGAIN parks in the entry's waiter field. Whichever worker holds the driver
reads the edge and wakes the task, and any worker may run its next step. A
park that finds an edge came since the read refuses, and the step reads
again. Each read that finds data spends one unit of the step's budget
(`COOP_BUDGET`, 128); once it is spent, a read reports `IO_YIELD` and the
step yields. A listening socket's registration accepts the same way:
`try_accept` gives the new descriptor (`accepted_fd`), non-blocking and
close-on-exec, and on EAGAIN the task parks with `park_read`. A cancel ends
a parked task; a full table refuses a registration by name:

```mojo module
from std.testing import assert_equal
from libc.unix_socket import unix_socketpair
from async_rt.reactor.socket_io import try_io_write
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    IO_READY,
    IO_WOULD_BLOCK,
    IO_YIELD,
    Registration,
    RegistrationLimitError,
    SharedReactor,
)
from async_rt.work_stealing.step_io import COOP_BUDGET, StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    StealableTask,
    TaskStep,
)

struct Reader(StealableTask):
    comptime Output = Int
    var reg: Registration
    var want: Int
    var got: Int
    var buf: List[UInt8]

    def __init__(out self, var reg: Registration, want: Int):
        self.reg = reg^
        self.want = want
        self.got = 0
        self.buf = List[UInt8](length=64, fill=UInt8(0))

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        while self.got < self.want:
            var attempt = self.reg.try_read(io, Span(self.buf))
            if attempt.kind() == IO_READY:
                if attempt.bytes() == 0:
                    return TaskStep[Int].error(String("the peer closed"))
                self.got += attempt.bytes()
            elif attempt.kind() == IO_YIELD:
                return TaskStep[Int].yielded()  # the budget is spent
            elif attempt.kind() == IO_WOULD_BLOCK:
                if self.reg.park_read(io, attempt):
                    return TaskStep[Int].parked()  # the next edge wakes it
                # an edge came since the read: read again
            else:
                return TaskStep[Int].error(
                    String("read failed, errno ") + String(attempt.errno())
                )
        return TaskStep[Int].done(self.got)


def main() raises:
    assert_equal(COOP_BUDGET, 128)
    assert_equal(StepIo().budget(), COOP_BUDGET)
    var rt = WorkStealingRuntime[Reader](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4, max_tasks=4, worker_threads=Optional[Int](2)
        )
    )
    var reactor = rt.reactor()
    var pair = unix_socketpair()
    var reader = rt.spawn(Reader(reactor.register(pair.first.raw()), want=200))
    var bytes = List[UInt8](length=200, fill=UInt8(7))
    _ = try_io_write(pair.second.raw(), Span(bytes))
    var read = reader^.join()
    assert_equal(read.take_value(), 200)

    var quiet = unix_socketpair()  # nothing is ever written to it
    var parked = rt.spawn(Reader(reactor.register(quiet.first.raw()), want=1))
    parked.cancel()  # from this thread; the task ends with no further step
    assert_equal(parked^.join().kind(), OUTCOME_CANCELLED)
    assert_equal(rt.metrics().workers[0].budget_yields, 0)
    _ = rt^  # every task's body, and with it its registration, is dropped

    var small = SharedReactor(max_registrations=1)
    var taken = small.register(pair.second.raw())
    var refused = String()
    try:
        _ = small.register(quiet.second.raw())
    except e:
        refused = String(e)
    assert_equal(refused, String(RegistrationLimitError(1)))
    _ = taken^  # drop a registration before its descriptor closes
    _ = pair^
    _ = quiet^
```

An accept, tried by hand with a `StepIo` of the caller's: an idle listener
would block and spends no budget; once a client connects, `try_accept`
gives the new descriptor, which the caller owns:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
)
from async_rt.runtime.tcp_stream import TcpListener
from async_rt.runtime.wake_primitives import cpu_pause
from async_rt.work_stealing.shared_reactor import (
    IO_READY,
    IO_WOULD_BLOCK,
    SharedReactor,
)
from async_rt.work_stealing.step_io import COOP_BUDGET, StepIo
from libc.owned_fd import OwnedFd


def main() raises:
    var reactor = SharedReactor(max_registrations=2)
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(8))
    var reg = reactor.register(listener.fd())
    var io = StepIo()
    var idle = reg.try_accept(io)
    assert_equal(idle.kind(), IO_WOULD_BLOCK)  # a task would park_read here
    assert_equal(idle.accepted_fd(), Int32(-1))
    assert_equal(io.budget(), COOP_BUDGET)

    var client = OwnedFd(socket_tcp_nonblocking())
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    _ = try_io_connect(client.raw(), Span[UInt8](addr))
    while True:
        var got = reg.try_accept(io)
        if got.kind() == IO_READY:
            var conn = OwnedFd(got.accepted_fd())  # the caller owns it
            assert_true(conn.raw() >= 0)
            break
        io = StepIo()
        cpu_pause()  # the connection is not queued yet
    _ = reg^  # drop a registration before its descriptor closes
    _ = listener^
    _ = client^  # the client's end stays open until the accept is done
```

A task waits for a deadline on a `Timer` of the shared reactor: it takes an
entry of the registration table, so timers and registrations share
`max_registrations`. The task parks on the timer, and whichever worker holds
the driver fires it, in a wait that lasts until the next deadline or in the
maintenance poll of a busy worker; a deadline that has passed fires at the
next turn. `timer_advance` moves the wheel's time by hand. Dropping a timer
takes it off the wheel: its task is not woken by it after that.

```mojo module
from std.testing import assert_equal, assert_true
from clock.clock import now_ns
from async_rt.runtime.wake_primitives import cpu_pause
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import SharedReactor
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import StealableTask, TaskStep
from async_rt.work_stealing.timers import Timer

struct Nap(StealableTask):
    comptime Output = Int
    var reactor: SharedReactor
    var after_ns: Int64
    var timer: Optional[Timer]
    var steps: Int

    def __init__(out self, reactor: SharedReactor, after_ns: Int64):
        self.reactor = reactor.clone()
        self.after_ns = after_ns
        self.timer = Optional[Timer]()
        self.steps = 0

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        self.steps += 1
        if not self.timer:
            var deadline = Int64(now_ns()) + self.after_ns
            try:
                self.timer = Optional[Timer](Timer(self.reactor, deadline_ns=deadline))
            except e:
                return TaskStep[Int].error(String(e))  # the table is full
        if self.timer.value().park(io):
            return TaskStep[Int].parked()  # the turn that fires it wakes the task
        return TaskStep[Int].done(self.steps)  # it has fired


def main() raises:
    var rt = WorkStealingRuntime[Nap](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4, max_tasks=4, worker_threads=Optional[Int](2)
        )
    )
    var reactor = rt.reactor()
    var hour = Int64(3_600_000_000_000)
    var long = rt.spawn(Nap(reactor, after_ns=hour))
    while rt.metrics().registrations != 1:  # its step has set its timer
        cpu_pause()
    while rt.metrics().parked_workers != 2:  # and has returned: it is parked
        cpu_pause()

    var short = rt.spawn(Nap(reactor, after_ns=Int64(2_000_000)))  # 2 ms
    var napped = short^.join()
    var steps = napped.take_value()
    # It parked once and the driver fired it: 2 steps; or its thread was held
    # past the deadline before the park, which then found it fired: 1.
    assert_true(steps == 1 or steps == 2)

    rt.timer_advance(0, rt.timer_now_ns(0) + 2 * hour)  # no one waits an hour
    var woke = long^.join()
    assert_equal(woke.take_value(), 2)
    _ = rt^  # keep the runtime alive until the joins have returned
```

A `SuspendableHandler` runs as a work-stealing task through `HandlerTask`.
Each step is handed a `ReactorHandle`: on the per-core runtime that is the
worker's `Reactor`; in a `HandlerTask` it is the task's `TaskReactor`, which
holds the registrations and timers the handler made through it and frees
them with the task. The handler parks by returning PARKED with the op id of
one of them, and whichever worker polls the shared reactor wakes the task.
Code that needs more of the per-core `Reactor` than the handle's calls
reaches it with `per_core_reactor`, and then compiles for the per-core
runtime only:

```mojo module
from std.testing import assert_equal, assert_true
from libc.unix_socket import unix_socketpair
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.per_core_reactor import per_core_reactor
from async_rt.reactor.reactor import (
    BACKEND_MOCK,
    OP_ID_ALLOC_BASE,
    Reactor,
)
from async_rt.reactor.reactor_handle import ReactorHandle
from async_rt.reactor.socket_io import try_io_write
from async_rt.runtime.suspendable_handler import (
    HandlerStepResult,
    PollPgRead,
    SuspendableHandler,
)
from async_rt.work_stealing.handler_task import HandlerTask, TaskReactor
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    RegistrationLimitError,
    SharedReactor,
)

struct ReadThree(SuspendableHandler):
    comptime Resp = Int
    var read: PollPgRead
    var started: Bool

    def __init__(out self, fd: Int32):
        self.read = PollPgRead(fd, 3)
        self.started = False

    def step[
        RH: ReactorHandle
    ](mut self, mut reactor: RH) raises -> HandlerStepResult[Int]:
        if self.started:
            _ = self.read.poll(reactor)
        else:
            self.started = True
            _ = self.read.start(reactor)  # registers through the handle
        if self.read.is_ready():
            return HandlerStepResult[Int].done(len(self.read.take_result()))
        return HandlerStepResult[Int].parked(self.read.op_id())


def next_op_id[RH: ReactorHandle](mut reactor: RH) -> Int64:
    return per_core_reactor(reactor).alloc_op_id()  # the per-core runtime only


def main() raises:
    var rt = WorkStealingRuntime[HandlerTask[ReadThree]](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4, max_tasks=4, worker_threads=Optional[Int](2)
        )
    )
    var pair = unix_socketpair()
    var task = rt.spawn(
        HandlerTask[ReadThree](ReadThree(pair.first.raw()), rt.reactor())
    )
    var bytes = List[UInt8](length=3, fill=UInt8(1))
    _ = try_io_write(pair.second.raw(), Span(bytes))
    var outcome = task^.join()
    assert_equal(outcome.take_value(), 3)
    _ = rt^

    # A TaskReactor's waits are entries of the shared reactor's table.
    var handle = TaskReactor(SharedReactor(max_registrations=1))
    var timer = handle.register_timer(Int64(1_000_000))
    var refused = String()
    try:
        _ = handle.register_read(pair.first.raw())
    except e:
        refused = String(e)
    assert_equal(refused, String(RegistrationLimitError(1)))
    handle.deregister(timer)

    var per_core = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    var read_id = per_core.register_read(pair.first.raw())
    assert_true(read_id >= OP_ID_ALLOC_BASE)
    assert_equal(next_op_id(per_core), read_id + 1)
    per_core.deregister(read_id)
    _ = pair^
```

Blocking work (file I/O, file-system requests, hashing a large buffer) goes
to the runtime's blocking pool: `blocking_threads` threads, fixed at start,
and a queue of `blocking_queue` jobs. A job is a value of the runtime's job
type, a `BlockingJob`. A task hands it to the pool with
`BlockingPool.spawn_blocking` and polls the `BlockingCall` it gets back. A
poll with no result yet leaves the task waiting in the call's completion
entry, and the step parks; the result, written on a pool thread, wakes the
task. A full queue refuses the job by name at once:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.work_stealing.blocking_pool import (
    BLOCKING_DONE,
    BLOCKING_YIELD,
    BlockingCall,
    BlockingJob,
    BlockingPool,
    BlockingQueueFullError,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import StealableTask, TaskStep

struct Sum(BlockingJob):
    comptime Output = Int
    var upto: Int

    def __init__(out self, upto: Int):
        self.upto = upto

    def run(mut self) -> Int:  # on a pool thread
        var total = 0
        for i in range(self.upto + 1):
            total += i
        return total


struct Summer(StealableTask):
    comptime Output = Int
    var pool: BlockingPool[Sum]
    var call: Optional[BlockingCall[Sum]]
    var upto: Int

    def __init__(out self, pool: BlockingPool[Sum], upto: Int):
        self.pool = pool.clone()
        self.call = Optional[BlockingCall[Sum]]()
        self.upto = upto

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        if not self.call:
            try:
                self.call = Optional[BlockingCall[Sum]](
                    self.pool.spawn_blocking(io, Sum(self.upto))
                )
            except e:
                return TaskStep[Int].error(String(e))  # the queue is full
        var got = self.call.value().poll(io)
        if got.kind() == BLOCKING_DONE:
            return TaskStep[Int].done(got.take_value())
        if got.kind() == BLOCKING_YIELD:
            return TaskStep[Int].yielded()
        return TaskStep[Int].parked()  # the result wakes the task


def main() raises:
    var rt = WorkStealingRuntime[Summer, Sum](
        WorkStealingConfig(
            blocking_queue=4,
            blocking_threads=2,
            max_registrations=8,
            max_tasks=4,
            worker_threads=Optional[Int](2),
        )
    )
    var pool = rt.blocking_pool()
    var task = rt.spawn(Summer(pool, 100))
    var outcome = task^.join()
    assert_equal(outcome.take_value(), 5050)

    # A thread outside the runtime may hand jobs over too; its `StepIo`
    # names no task, so nothing is woken, and it polls until the result is
    # there. Each call's op id names its own completion entry.
    var io = StepIo()
    var first = pool.spawn_blocking(io, Sum(10))
    var second = pool.spawn_blocking(io, Sum(20))
    assert_true(first.op_id() != second.op_id())
    var got = first.poll(io)
    while got.kind() != BLOCKING_DONE:
        got = first.poll(io)
    assert_equal(got.take_value(), 55)
    var also = second.poll(io)
    while also.kind() != BLOCKING_DONE:
        also = second.poll(io)
    assert_equal(also.take_value(), 210)
    while rt.metrics().blocking_busy != 0:  # a thread counts its job done
        pass  # after it wrote the result
    var m = rt.metrics()
    assert_equal(m.blocking_queue_depth, 0)
    assert_equal(m.blocking_refused, 0)
    assert_equal(
        String(BlockingQueueFullError(4)),
        "work-stealing runtime: blocking queue full (blocking_queue=4)",
    )
    _ = first^
    _ = second^
    _ = pool^
    _ = rt^
```

A task never blocks its worker to wait for another task, a channel, a notify
or a lock. Each of these waits takes a completion entry of the shared
reactor (so they count against `max_registrations`), the task leaves its
waiter token there and parks, and whoever finishes the wait, on any thread,
signals the entry and the task is woken. A task waits for another task's
outcome on the `TaskJoin` that `spawn_with_task_join` gives; it receives from
a `task_channel` (an mpsc channel) with `try_recv` and `park`, as a socket
read does; `TaskNotify` has tokio's `Notify` semantics; `TaskMutex` hands its
lock to the waits in the order they came. The notify and the mutex queue at
most `max_waiters` waits, a size fixed when they are made; past it
`TaskNotify.notified()` and `TaskMutex.lock()` raise with
`WaiterLimitError`'s message, `work-stealing runtime: waiter limit reached
(max_waiters=N)`. A channel closes only on `close()`: a `TaskReceiver` whose
senders are all dropped without one stays parked, so a program closes it
from one sender when it sends its last value:

```mojo module
from std.testing import assert_equal
from async_rt.channel.spsc import TRY_SEND_CLOSED, TRY_SEND_OK
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import StealableTask, TaskStep
from async_rt.work_stealing.task_channel import (
    RECV_CLOSED,
    RECV_VALUE,
    RECV_YIELD,
    TaskReceiver,
    task_channel,
)
from async_rt.work_stealing.task_join import TaskJoin
from async_rt.work_stealing.task_mutex import TaskLock, TaskMutex
from async_rt.work_stealing.task_notify import TaskNotified, TaskNotify
from async_rt.work_stealing.waits import WAIT_DONE, WAIT_PENDING, WAIT_YIELD

struct Job(StealableTask):
    comptime Output = Int
    var rx: Optional[TaskReceiver[Int]]  # a summer: receives until closed,
    var total: Optional[TaskMutex[Int]]  # then adds its sum under the lock
    var lock: Optional[TaskLock[Int]]
    var child: Optional[TaskJoin[Int]]  # a parent: joins its child
    var notify: Optional[TaskNotify]  # a waiter: waits for a notification
    var wait: Optional[TaskNotified]
    var sum: Int

    def __init__(out self):
        self.rx = Optional[TaskReceiver[Int]]()
        self.total = Optional[TaskMutex[Int]]()
        self.lock = Optional[TaskLock[Int]]()
        self.child = Optional[TaskJoin[Int]]()
        self.notify = Optional[TaskNotify]()
        self.wait = Optional[TaskNotified]()
        self.sum = 0

    @staticmethod
    def summer(var rx: TaskReceiver[Int], total: TaskMutex[Int]) -> Self:
        var job = Self()
        job.rx = Optional[TaskReceiver[Int]](rx^)
        job.total = Optional[TaskMutex[Int]](total.clone())
        return job^

    @staticmethod
    def parent(var child: TaskJoin[Int]) -> Self:
        var job = Self()
        job.child = Optional[TaskJoin[Int]](child^)
        return job^

    @staticmethod
    def waiter(notify: TaskNotify) -> Self:
        var job = Self()
        job.notify = Optional[TaskNotify](notify.clone())
        return job^

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        if self.child:
            var joined = self.child.value().poll(io)
            if joined.kind() == WAIT_PENDING:
                return TaskStep[Int].parked()  # the child's end wakes it
            if joined.kind() == WAIT_YIELD:
                return TaskStep[Int].yielded()
            var outcome = joined.take_value()
            return TaskStep[Int].done(outcome.take_value() * 2)
        if self.notify:
            if not self.wait:
                try:
                    self.wait = Optional[TaskNotified](self.notify.value().notified())
                except e:
                    return TaskStep[Int].error(String(e))  # a limit was reached
            var kind = self.wait.value().poll(io)
            if kind == WAIT_PENDING:
                return TaskStep[Int].parked()  # a notify_one wakes it
            if kind == WAIT_YIELD:
                return TaskStep[Int].yielded()
            return TaskStep[Int].done(1)
        while not self.lock:
            var got = self.rx.value().try_recv(io)
            if got.kind() == RECV_VALUE:
                self.sum += got.take_value()
                continue
            if got.kind() == RECV_YIELD:
                return TaskStep[Int].yielded()
            if got.kind() == RECV_CLOSED:
                try:
                    self.lock = Optional[TaskLock[Int]](self.total.value().lock())
                except e:
                    return TaskStep[Int].error(String(e))
                break
            if self.rx.value().park(io, got):
                return TaskStep[Int].parked()  # a send or a close wakes it
        var locked = self.lock.value().poll(io)
        if locked.kind() == WAIT_PENDING:
            return TaskStep[Int].parked()  # the unlock before it wakes it
        if locked.kind() == WAIT_YIELD:
            return TaskStep[Int].yielded()
        var `guard` = locked.take_value()
        `guard`.set_data(`guard`.data() + self.sum)
        return TaskStep[Int].done(self.sum)  # dropping the guard unlocks


def main() raises:
    var rt = WorkStealingRuntime[Job](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=8,
            max_tasks=8,
            worker_threads=Optional[Int](2),
        )
    )
    var total = TaskMutex[Int](rt.reactor(), 0, max_waiters=4)
    var ch = task_channel[Int](rt.reactor(), UInt(8))
    var tx = ch.take_sender()  # any thread may send; `clone` for more
    var child = rt.spawn_with_task_join(Job.summer(ch.take_receiver(), total))
    assert_equal(child.is_finished(), False)  # it waits for the channel
    var parent = rt.spawn(Job.parent(child^))  # no handle for the child
    for i in range(1, 5):
        assert_equal(tx.try_send(i), TRY_SEND_OK)
    tx.close()
    var doubled = parent^.join()
    assert_equal(doubled.take_value(), 20)

    var notify = TaskNotify(rt.reactor(), max_waiters=4)
    var waiter = rt.spawn(Job.waiter(notify))
    notify.notify_one()  # stored as a permit if the waiter has not come yet
    var woke = waiter^.join()
    assert_equal(woke.take_value(), 1)
    # Waits made and polled by hand: the test's `StepIo` names no task.
    var io = StepIo()
    var first = notify.notified()
    var second = notify.notified()
    notify.notify_waiters()  # wakes the waits queued now; stores no permit
    assert_equal(first.poll(io), WAIT_DONE)
    assert_equal(second.poll(io), WAIT_DONE)
    var later = notify.notified()
    assert_equal(later.poll(io), WAIT_PENDING)
    _ = first^
    _ = second^
    _ = later^

    var spare = task_channel[Int](rt.reactor(), UInt(2))
    var rx = spare.take_receiver()
    var to_rx = spare.take_sender()
    rx.close()  # a send after the receiver closed is refused
    assert_equal(to_rx.try_send(1), TRY_SEND_CLOSED)
    _ = rx^
    _ = to_rx^

    # The test's thread takes the lock by hand too.
    var lock = total.lock()
    var held = lock.poll(io)
    var `guard` = held.take_value()
    assert_equal(`guard`.data(), 10)
    _ = `guard`^
    _ = lock^
    _ = tx^
    _ = rt^
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/async_rt`, version 0.1.0 (`mopm.toml`). The library is `src/async_rt/`, its tests are `tests/`. It depends on async_api, atomic_alias, clock, containers, host_probe, libc, log, retry and sync, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_api >=0.1,<0.2`, `mojo-komira-ai.atomic_alias >=0.1,<0.2`, `mojo-komira-ai.clock >=0.1,<0.2`, `mojo-komira-ai.containers >=0.1,<0.2`, `mojo-komira-ai.host_probe >=0.1,<0.2`, `mojo-komira-ai.libc >=0.1,<0.2`, `mojo-komira-ai.log >=0.1,<0.2`, `mojo-komira-ai.retry >=0.1,<0.2` and `mojo-komira-ai.sync >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `async_rt` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/async_rt:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.async_rt-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:async_rt` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
