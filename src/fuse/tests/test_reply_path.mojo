# =============================================================================
# fuse/tests/test_reply_path.mojo — the reply of a READ: by splice through a
# pooled pipe, or by `pread` into a pooled buffer and one write; a fixed pool
# that a request past it waits on.
# =============================================================================
#
# The cases follow `src/reply_path/tests.rs` of `crates/tsfuse` (SHA-256
# 9b9b714098221c314d8de093d0e36055e49cca47c7155b3baffe8d6c6e41dc13) of
# komira-ai/tierstore, for the code of `src/reply_path.rs` (SHA-256
# a0cea18e3f48128b212557e1e4f97957596a67fc37e43771badcfdf079230c44). As
# there, a regular file stands in for the device where a reply is spliced (a
# file takes a splice and a write, and keeps the bytes for the test to read);
# the pool's case runs on datagram socket pairs, so that each reply is one
# message on its own descriptor. Each test holds that:
#   * with one slot, a second READ waits for it while the first holds it, and
#     is answered, on its own descriptor, once the first is committed;
#   * a reply of at least `splice_min` bytes is spliced, its header naming
#     exactly the bytes spliced; one below it, every reply when
#     `splice_min` is none, and an empty one go by `pread` and one write;
#   * a READ that meets the end of the data first is answered with the bytes
#     there; one at or past the end is a bare header; an unaligned offset is
#     spliced whole; offsets are the request's own, never a file position;
#   * the pipes are sized for the largest reply at the worst offset; a size
#     the kernel refuses is halved while above the default, and a reply that
#     does not fit the pipe it got goes by `pread`;
#   * a fill discarded writes nothing and gives the replier back, a fill
#     dropped answers EIO; either way the slot comes back;
#   * a splice the device refuses with EINVAL is written again from the
#     drained pipe; any other device error is refused `WRITE`, counts
#     nothing, and leaves the slot's pipe empty for the next reply;
#   * data that cannot be read is refused `DATA` and the request answered
#     EIO; a READ larger than `max_data`, and a configuration out of range,
#     are refused `OUT_OF_RANGE`.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.io_lane import IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from fuse import (
    Errno,
    FuseDevice,
    InitOut,
    InitFlags,
    MountRefusal,
    Negotiated,
    OutHeader,
    Replier,
    ReplyConfig,
    ReplyCounts,
    ReplyPath,
    SPLICE_MIN,
)
from fuse.reply_path import MAX_SLOTS, _grant, _slots_for
from libc.owned_fd import OwnedFd
from libc.pipe import make_pipe
from libc.posix_io import RawWriteFd
from libc.unix_socket import SocketKind, recv_frame, send_frame, unix_socketpair
from runtime_paths import test_tmpdir

comptime _MARKER: UInt8 = 0xEE
comptime _EPERM: Int64 = -1


def _scratch(name: String) raises -> String:
    var dir = test_tmpdir() + "/reply-path"
    makedirs(dir, exist_ok=True)
    return dir + "/" + name


def _byte(offset: Int) -> UInt8:
    return UInt8((offset * 7 + 3) % 251)


def _content(offset: Int, length: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=length)
    for i in range(length):
        out.append(_byte(offset + i))
    return out^


def _data(name: String, size: Int) raises -> FuseDevice:
    """A scratch file of `size` bytes of `_content`, open: `FuseDevice.open`
    is a plain `open(2)`, read-write."""
    var path = _scratch(name)
    var bytes = _content(0, size)
    with open(path, "w") as f:
        f.write_bytes(Span(bytes))
    return FuseDevice.open(path)


def _own(fd: Int32) raises -> OwnedFd:
    """A descriptor of the open file `fd` that the caller owns alone, passed
    over a socket pair (SCM_RIGHTS); `fd`'s owner stays alive until this
    returns."""
    var carrier = unix_socketpair(SocketKind.DATAGRAM)
    var one: List[UInt8] = [0]
    _ = send_frame(carrier.first.raw(), Span(one), fd)
    var buf = List[UInt8](length=1, fill=0)
    var got = recv_frame(carrier.second.raw(), Span(buf))
    _ = carrier^
    return got.descriptor.take()


struct _FileDevice(Movable):
    """A scratch file standing in for the device: it takes a splice and a
    write, and keeps what they wrote."""

    var path: String
    var device: ArcPointer[FuseDevice]

    def __init__(out self, name: String) raises:
        self.path = _scratch(name)
        with open(self.path, "w") as f:
            f.write(String())
        self.device = ArcPointer(FuseDevice.open(self.path))

    def written(self) raises -> List[UInt8]:
        with open(self.path, "r") as f:
            return f.read_bytes()


struct _Wire(Movable):
    """A datagram socket pair standing in for one descriptor: the server's
    device and the kernel's end."""

    var device: ArcPointer[FuseDevice]
    var kernel: OwnedFd

    def __init__(out self) raises:
        var pair = unix_socketpair(SocketKind.DATAGRAM)
        var mine = OwnedFd(Int32(-1))
        var theirs = OwnedFd(Int32(-1))
        swap(mine, pair.first)
        swap(theirs, pair.second)
        self.device = ArcPointer(FuseDevice.from_fd(mine^))
        self.kernel = theirs^

    def next(self) raises -> List[UInt8]:
        var buf = List[UInt8](length=65536, fill=0)
        var n = recv_frame(self.kernel.raw(), Span(buf)).byte_count
        return List[UInt8](Span(buf)[0:n])

    def mark(self) raises:
        var marker: List[UInt8] = [_MARKER]
        self.device[].write_reply(Span(marker))

    def nothing_else(self) raises:
        self.mark()
        var got = self.next()
        assert_equal(len(got), 1)
        assert_equal(got[0], _MARKER)


def _reply(unique: UInt64, data: List[UInt8]) -> List[UInt8]:
    var out = OutHeader.success(unique, len(data)).encode()
    out.extend(Span(data))
    return out^


def _eio(unique: UInt64) -> List[UInt8]:
    return OutHeader.failure(unique, Errno.EIO).encode()


def _config(
    max_data: Int, splice_min: Optional[Int] = SPLICE_MIN, slots: Int = 1
) -> ReplyConfig:
    return ReplyConfig(splice_min=splice_min, max_data=max_data, slots=slots)


def _send(
    path: ReplyPath, data: FuseDevice, unique: UInt64, offset: Int, length: Int
) raises -> Tuple[Bool, List[UInt8]]:
    """Fills and commits one reply to a new file device: whether it was
    spliced, and the device's bytes."""
    var dev = _FileDevice("send-" + String(unique))
    var filled = path.fill(Replier(unique, dev.device), data.raw(), offset, length)
    var spliced = filled.is_spliced()
    filled^.commit()
    return (spliced, dev.written())


def _counts(splice_bytes: Int, pread_bytes: Int) -> ReplyCounts:
    return ReplyCounts(splice_bytes=splice_bytes, pread_bytes=pread_bytes)


def _lane() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _sink, BACKEND_MOCK)
    rt.attach_io_workers(1, _sink, BACKEND_MOCK)
    rt.start()
    return rt^


def _sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


struct _FillAndCommit(IoWork):
    """On an I/O lane thread: one READ reply, filled and committed."""

    var path: ReplyPath
    var replier: Optional[Replier]
    var data: Int32
    var offset: Int
    var length: Int

    def __init__(
        out self,
        path: ReplyPath,
        var replier: Replier,
        data: Int32,
        offset: Int,
        length: Int,
    ):
        self.path = path.copy()
        self.replier = Optional(replier^)
        self.data = data
        self.offset = offset
        self.length = length

    def run(mut self) raises:
        var filled = self.path.fill(
            self.replier.take(), self.data, self.offset, self.length
        )
        filled^.commit()


def test_a_request_past_the_pool_waits_and_is_not_dropped() raises:
    var path = ReplyPath(_config(4096, splice_min=None, slots=1))
    var data = _data("pool", 8192)
    var first = _Wire()
    var second = _Wire()
    var held = path.fill(Replier(1, first.device), data.raw(), 0, 4096)
    assert_equal(path.waiting(), 0)

    var lane = _lane()
    var sub = submit_blocking(
        lane.dispatcher(),
        _FillAndCommit(path, Replier(2, second.device), data.raw(), 4096, 4096),
    )
    var ticket = sub.take_ticket()
    # The progress event: the second READ is waiting for the one slot.
    while path.waiting() == 0:
        pass
    # Written while it waits, so its reply, when it comes, follows this.
    second.mark()
    held^.commit()
    _ = ticket^.wait()

    assert_true(first.next() == _reply(1, _content(0, 4096)))
    var marker = second.next()
    assert_equal(len(marker), 1)
    assert_equal(marker[0], _MARKER)
    assert_true(second.next() == _reply(2, _content(4096, 4096)))
    assert_equal(path.waiting(), 0)
    assert_true(path.counts() == _counts(0, 8192))
    first.nothing_else()
    second.nothing_else()
    lane.shutdown()
    _ = data^


def test_a_reply_of_exactly_the_threshold_is_spliced_and_its_header_names_the_bytes_spliced() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("threshold", 65536)
    var got = _send(path, data, 3, 0, SPLICE_MIN)
    assert_true(got[0])
    assert_true(got[1] == _reply(3, _content(0, SPLICE_MIN)))
    assert_true(path.counts() == _counts(SPLICE_MIN, 0))


def test_a_reply_one_byte_under_the_threshold_goes_by_pread_and_one_write() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("under", 65536)
    var got = _send(path, data, 4, 0, SPLICE_MIN - 1)
    assert_false(got[0])
    assert_true(got[1] == _reply(4, _content(0, SPLICE_MIN - 1)))
    assert_true(path.counts() == _counts(0, SPLICE_MIN - 1))


def test_without_a_splice_minimum_every_reply_goes_by_pread() raises:
    var path = ReplyPath(_config(65536, splice_min=None))
    var data = _data("no-min", 65536)
    var got = _send(path, data, 5, 0, 65536)
    assert_false(got[0])
    assert_true(got[1] == _reply(5, _content(0, 65536)))
    assert_true(path.counts() == _counts(0, 65536))


def test_an_empty_read_is_a_bare_header_even_with_a_threshold_of_zero() raises:
    var path = ReplyPath(_config(4096, splice_min=0))
    var data = _data("empty", 4096)
    var got = _send(path, data, 6, 0, 0)
    assert_false(got[0])
    assert_true(got[1] == _reply(6, List[UInt8]()))


def test_a_spliced_read_that_reaches_the_end_first_is_built_again_by_pread() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("eof-first", 20000)
    var got = _send(path, data, 7, 8192, SPLICE_MIN)
    assert_false(got[0])
    assert_true(got[1] == _reply(7, _content(8192, 20000 - 8192)))
    assert_true(path.counts() == _counts(0, 20000 - 8192))
    # The pipe the failed splice filled was emptied: the next reply is
    # spliced whole behind its own header.
    var next = _send(path, data, 8, 0, SPLICE_MIN)
    assert_true(next[0])
    assert_true(next[1] == _reply(8, _content(0, SPLICE_MIN)))


def test_a_read_at_or_past_the_end_is_an_empty_reply() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("past-eof", 100)
    assert_true(_send(path, data, 9, 100, SPLICE_MIN)[1] == _reply(9, List[UInt8]()))
    assert_true(_send(path, data, 10, 5000, SPLICE_MIN)[1] == _reply(10, List[UInt8]()))


def test_a_read_at_an_unaligned_offset_is_spliced_whole() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("unaligned", 65536 + 100)
    var got = _send(path, data, 11, 100, 65536)
    assert_true(got[0])
    assert_true(got[1] == _reply(11, _content(100, 65536)))


def test_replies_take_their_own_offsets_in_any_order() raises:
    var path = ReplyPath(_config(65536, slots=2))
    var data = _data("offsets", 65536)
    var a = _FileDevice("offsets-a")
    var b = _FileDevice("offsets-b")
    var first = path.fill(Replier(12, a.device), data.raw(), 0, SPLICE_MIN)
    var second = path.fill(Replier(13, b.device), data.raw(), 40000, 1000)
    second^.commit()
    first^.commit()
    assert_true(a.written() == _reply(12, _content(0, SPLICE_MIN)))
    assert_true(b.written() == _reply(13, _content(40000, 1000)))
    # Kept open to here: a value is destroyed after its last use.
    _ = data^


def test_the_pipe_is_sized_for_the_largest_reply_at_the_worst_offset() raises:
    var path = ReplyPath(_config(262144))
    assert_true(path.pipe_size() >= 262144 + 2 * 4096, String(path.pipe_size()))
    assert_equal(path.config().max_data, 262144)
    var data = _data("worst-offset", 262144 + 4096)
    var got = _send(path, data, 14, 4095, 262144)
    assert_true(got[0])
    assert_true(got[1] == _reply(14, _content(4095, 262144)))


def _refuse_all(fd: Int32, bytes: Int) -> Int64:
    return _EPERM


def _grant_up_to_256_kib(fd: Int32, bytes: Int) -> Int64:
    if bytes <= 262144:
        return Int64(bytes)
    return _EPERM


def test_a_refused_pipe_size_is_halved_while_it_is_above_the_default() raises:
    var want = 1048576 + 8192
    # 1056768, 528384 and 264192 are refused; 132096 is the first granted.
    assert_equal(_grant[_grant_up_to_256_kib](Int32(-1), want, 65536), 132096)
    assert_equal(_grant[_refuse_all](Int32(-1), want, 65536), 65536)
    # A size at or below the default is never asked for.
    assert_equal(_grant[_refuse_all](Int32(-1), 65536, 65536), 65536)
    assert_equal(_grant[_grant_up_to_256_kib](Int32(-1), 4096, 65536), 65536)


def test_a_reply_that_does_not_fit_the_pipe_it_got_goes_by_pread() raises:
    # Every size refused: each pipe keeps its default (at most 1 MiB, with
    # 64 KiB pages), too small for a 2 MiB reply and its header.
    var max_data = 2 * 1048576
    var path = ReplyPath._with_pipes[_refuse_all](_config(max_data))
    assert_true(path.pipe_size() < max_data, String(path.pipe_size()))
    var data = _data("no-fit", max_data)
    var big = _send(path, data, 15, 0, max_data)
    assert_false(big[0])
    assert_true(big[1] == _reply(15, _content(0, max_data)))
    var small = _send(path, data, 16, 0, SPLICE_MIN)
    assert_true(small[0])
    assert_true(small[1] == _reply(16, _content(0, SPLICE_MIN)))


def test_a_reply_needs_a_pipe_buffer_for_the_header_and_one_per_page_it_touches() raises:
    assert_equal(_slots_for(0, 0, 4096), 1)
    assert_equal(_slots_for(12345, 0, 4096), 1)
    assert_equal(_slots_for(0, 1, 4096), 2)
    assert_equal(_slots_for(0, 4096, 4096), 2)
    assert_equal(_slots_for(1, 4096, 4096), 3)
    assert_equal(_slots_for(4095, 1, 4096), 2)
    assert_equal(_slots_for(4095, 2, 4096), 3)
    assert_equal(_slots_for(8192, 8192, 4096), 3)


def test_a_fill_discarded_writes_nothing_and_gives_the_replier_back() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("discard", 65536)
    var dev = _FileDevice("discard-dev")
    var filled = path.fill(Replier(17, dev.device), data.raw(), 0, SPLICE_MIN)
    assert_true(filled.is_spliced())
    assert_equal(filled.length(), SPLICE_MIN)
    var replier = filled^.discard()
    assert_equal(len(dev.written()), 0)
    assert_equal(replier.unique(), 17)
    # The one slot is back, its pipe empty.
    var next = _send(path, data, 18, 0, SPLICE_MIN)
    assert_true(next[1] == _reply(18, _content(0, SPLICE_MIN)))
    replier^.ok(Span(_content(0, 3)))
    assert_true(dev.written() == _reply(17, _content(0, 3)))
    assert_true(path.counts() == _counts(SPLICE_MIN, 0))


def test_a_dropped_fill_answers_eio_and_gives_its_slot_back() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("dropped", 65536)
    var dev = _FileDevice("dropped-dev")
    _ = path.fill(Replier(19, dev.device), data.raw(), 0, SPLICE_MIN)
    assert_true(dev.written() == _eio(19))
    # The one slot is back, and the pipe the dropped fill filled is empty:
    # the next reply is spliced whole behind its own header.
    var next = _send(path, data, 20, 0, SPLICE_MIN)
    assert_true(next[0])
    assert_true(next[1] == _reply(20, _content(0, SPLICE_MIN)))
    assert_true(path.counts() == _counts(SPLICE_MIN, 0))


def test_a_splice_the_device_refuses_with_einval_is_written_again_from_the_drained_pipe() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("einval", 65536)
    var dev = _FileDevice("einval-dev")
    # The same file, in append mode: splice(2) refuses it with EINVAL, a
    # write takes it.
    var append = RawWriteFd.open_existing_append(dev.path)
    var device = ArcPointer(FuseDevice.from_fd(_own(append.raw())))
    _ = append^
    var filled = path.fill(Replier(21, device), data.raw(), 0, SPLICE_MIN)
    assert_true(filled.is_spliced())
    filled^.commit()
    assert_true(dev.written() == _reply(21, _content(0, SPLICE_MIN)))
    assert_true(path.counts() == _counts(0, SPLICE_MIN))
    # Kept open to here: a value is destroyed after its last use.
    _ = data^


def test_a_device_error_is_refused_write_counts_nothing_and_empties_the_pipe() raises:
    var path = ReplyPath(_config(65536))
    var data = _data("device-error", 65536)
    # The read end of a pipe takes neither a splice nor a write: EBADF.
    var pipe = make_pipe()
    var device = ArcPointer(FuseDevice.from_fd(_own(pipe.read_end.raw())))
    _ = pipe^
    var spliced = String()
    var filled = path.fill(Replier(22, device), data.raw(), 0, SPLICE_MIN)
    try:
        filled^.commit()
    except e:
        assert_true(e.refusal == MountRefusal.WRITE)
        assert_equal(e.errno, 9)
        spliced = e.message
    assert_equal(
        spliced, "splicing a FUSE reply of 16400 bytes failed: EBADF (errno 9)"
    )
    var written = String()
    var by_pread = path.fill(Replier(23, device), data.raw(), 0, 10)
    try:
        by_pread^.commit()
    except e:
        written = e.message
    assert_equal(
        written, "writing a FUSE reply of 26 bytes failed: EBADF (errno 9)"
    )
    assert_true(path.counts() == _counts(0, 0))
    var next = _send(path, data, 24, 0, SPLICE_MIN)
    assert_true(next[0])
    assert_true(next[1] == _reply(24, _content(0, SPLICE_MIN)))


def test_data_that_cannot_be_read_is_refused_data_and_answered_eio() raises:
    var path = ReplyPath(_config(65536))
    # Open for writing only: neither splice(2) nor pread(2) reads it.
    var unreadable = RawWriteFd.open_truncate(_scratch("unreadable"))
    var dev = _FileDevice("unreadable-dev")
    var refused = String()
    try:
        _ = path.fill(Replier(25, dev.device), unreadable.raw(), 0, SPLICE_MIN)
    except e:
        assert_true(e.refusal == MountRefusal.DATA)
        assert_equal(e.errno, 9)
        refused = e.message
    assert_equal(
        refused,
        "reading 16384 bytes at 0 of descriptor "
        + String(unreadable.raw())
        + " failed: EBADF (errno 9)",
    )
    assert_true(dev.written() == _eio(25))
    var data = _data("after-unreadable", 65536)
    var next = _send(path, data, 26, 0, SPLICE_MIN)
    assert_true(next[1] == _reply(26, _content(0, SPLICE_MIN)))


def test_a_read_outside_the_reply_path_is_refused_and_answered_eio() raises:
    var path = ReplyPath(_config(4096))
    var data = _data("too-large", 8192)
    var dev = _FileDevice("too-large-dev")
    var large = String()
    try:
        _ = path.fill(Replier(27, dev.device), data.raw(), 0, 4097)
    except e:
        assert_true(e.refusal == MountRefusal.OUT_OF_RANGE)
        large = e.message
    assert_equal(
        large, "a READ of 4097 bytes at 0 is outside a reply path of 4096 bytes"
    )
    var negative = String()
    try:
        _ = path.fill(Replier(28, dev.device), data.raw(), -1, 10)
    except e:
        negative = e.message
    assert_equal(
        negative, "a READ of 10 bytes at -1 is outside a reply path of 4096 bytes"
    )
    var short = String()
    try:
        _ = path.fill(Replier(29, dev.device), data.raw(), 0, -1)
    except e:
        short = e.message
    assert_equal(
        short, "a READ of -1 bytes at 0 is outside a reply path of 4096 bytes"
    )
    var all = _eio(27)
    all.extend(Span(_eio(28)))
    all.extend(Span(_eio(29)))
    assert_true(dev.written() == all)
    # Kept open to here: a value is destroyed after its last use.
    _ = data^


def _refused(config: ReplyConfig) -> String:
    try:
        _ = ReplyPath(config)
    except e:
        if e.refusal == MountRefusal.OUT_OF_RANGE:
            return e.message
        return String(e.refusal)
    return "accepted"


def test_a_configuration_out_of_range_is_refused() raises:
    assert_equal(
        _refused(_config(4096, slots=0)),
        "a reply path of 0 slots of 4096 bytes: slots are 1 to 1024, bytes 0"
        " or more",
    )
    assert_equal(
        _refused(_config(4096, slots=MAX_SLOTS + 1)),
        "a reply path of 1025 slots of 4096 bytes: slots are 1 to 1024, bytes"
        " 0 or more",
    )
    assert_equal(
        _refused(_config(-1, slots=1)),
        "a reply path of 1 slots of -1 bytes: slots are 1 to 1024, bytes 0 or"
        " more",
    )
    assert_equal(_refused(_config(0, slots=1)), "accepted")


def _negotiated(max_pages: UInt16) -> Negotiated:
    var reply = InitOut(major=7, minor=45, max_pages=max_pages)
    return Negotiated(
        minor=45,
        offered=InitFlags.EMPTY,
        granted=InitFlags.EMPTY,
        missing=InitFlags.EMPTY,
        reply=reply,
    )


def test_a_session_config_sizes_for_its_max_pages_or_the_kernels_default_of_32() raises:
    var large = ReplyConfig.for_session(_negotiated(256), 4)
    var default = ReplyConfig.for_session(_negotiated(0), 4)
    assert_equal(large.max_data, 8 * default.max_data)
    assert_true(default.max_data >= 32 * 4096)
    assert_equal(default.max_data % 32, 0)
    assert_equal(large.slots, 4)
    assert_equal(large.splice_min.value(), SPLICE_MIN)


def test_a_copy_of_a_reply_path_shares_its_pool_and_counts() raises:
    var path = ReplyPath(_config(4096, splice_min=None))
    var other = path.copy()
    var data = _data("copy", 4096)
    _ = _send(other, data, 30, 0, 100)
    assert_true(path.counts() == _counts(0, 100))
    assert_equal(path.pipe_size(), other.pipe_size())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
