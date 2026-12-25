# =============================================================================
# fuse/reply_path.mojo — the reply of a READ: by splice(2) through a pooled
# pipe, or by pread(2) into a pooled buffer and one write.
# =============================================================================
#
# Ported from `crates/tsfuse/src/reply_path.rs` (komira-ai/tierstore), with a
# pool fixed at start in place of its growing one.
#
# TWO STEPS. `fill` reads the bytes (into a pipe, behind the reply's header,
# or into a buffer) and gives a `Filled`; the caller rechecks what it read,
# then `commit`s the reply or `discard`s the bytes and gets its `Replier`
# back. A `Filled` dropped instead answers EIO.
#
# SPLICE. `fill` writes the 16-byte header into the slot's empty pipe, then
# splices the data in until the whole length is there; `commit` splices the
# pipe into the request's own descriptor in one call. The header names
# exactly the bytes in the pipe: a splice that ends short (the data ends
# first) or fails empties the pipe, and the reply is built by `pread`, whose
# header is written after the read from the bytes read. Should the
# descriptor refuse a spliced reply with EINVAL (the kernel then takes
# nothing from the pipe and the request stays answerable), the pipe is
# drained into the slot's buffer and written again with one write.
#
# PIPE SIZE. A pipe holds a number of buffers (its size over the page size):
# the header takes one, and the data one per page of the file it touches, so
# a reply of `len` bytes at `offset` needs `1 + ceil((offset % page + len) /
# page)` (`_slots_for`). Every pipe is asked, at start, to hold the largest
# reply at the worst offset. Where the kernel refuses (EPERM past
# fs.pipe-max-size without CAP_SYS_RESOURCE) half is asked for, and so on
# while above the pipe's default (`_grant`); a reply that does not fit the
# pipe it got goes by `pread`. Every splice is SPLICE_F_NONBLOCK, so a
# miscount is a short count and a `pread` reply, never a blocked thread.
#
# THRESHOLD. A reply of at least `splice_min` data bytes (`SPLICE_MIN`, 16
# KiB, to start) is spliced; a smaller one, an empty one, and every reply
# when `splice_min` is none go by `pread`.
#
# THE POOL. `slots` slots, each one pipe and one buffer of `max_data` bytes
# behind room for the header, all made at start; nothing is made or grown
# afterwards. A slot is taken by reading its token, its index as 4 bytes,
# from a pipe that holds the token of every free slot, and given back by
# writing the token there again (the jobserver's way). So a fill that finds
# no free slot waits in the kernel, in that read, and goes on with the first
# slot given back: it is never refused and never dropped. The token is the
# right to the slot: only its holder touches the slot's pipe and buffer.
# `waiting()` counts the fills at that read. At most `MAX_SLOTS` (1024)
# slots: their tokens fit the one page any pipe holds.
#
# COUNTS. `counts()` holds the data bytes of the replies written each way
# (`splice_bytes_total` and `pread_bytes_total` of `tsfuse`).
#
# A `ReplyPath` is a handle to its pool: a copy shares it, so one is made at
# start and a copy given to every thread that replies.
# =============================================================================

from std.atomic import Atomic
from std.memory import ArcPointer

from containers.slab import Slab
from libc.owned_fd import OwnedFd

from fuse._sys import (
    _page_size,
    _pipe,
    _pipe_size,
    _pread,
    _read,
    _set_pipe_size,
    _splice,
    _write,
)
from fuse.abi import OUT_HEADER_LEN
from fuse.device import FuseDevice
from fuse.header import OutHeader
from fuse.init import Negotiated
from fuse.mount_error import MountError, MountRefusal, _checked, _need
from fuse.replier import Replier
from fuse.wire_bytes import _put_u32, _u32

comptime SPLICE_MIN: Int = 16 * 1024
"""The starting splice threshold: replies of fewer data bytes go by
`pread`."""

comptime MAX_SLOTS: Int = 1024
"""The most slots a reply path holds: their 4-byte tokens fill one page."""

# The `max_pages` of a connection whose INIT reply did not carry
# `FUSE_MAX_PAGES` (the kernel's `FUSE_DEFAULT_MAX_PAGES_PER_REQ`).
comptime _DEFAULT_MAX_PAGES: Int = 32

comptime _EINVAL: Int64 = -22


@fieldwise_init
struct ReplyConfig(Copyable, Movable):
    """How a `ReplyPath` sends READ replies."""

    var splice_min: Optional[Int]
    """Replies of at least this many data bytes are spliced; none sends
    every reply by `pread`."""
    var max_data: Int
    """The data bytes of the largest READ reply: every buffer holds it, and
    every pipe is sized for it."""
    var slots: Int
    """How many replies are filled at once, 1 to `MAX_SLOTS`: one per
    thread that replies is enough. A fill past them waits for one."""

    @staticmethod
    def for_session(negotiated: Negotiated, slots: Int) -> ReplyConfig:
        """The configuration for replies to `negotiated`'s connection: the
        starting threshold, and room for a READ of the connection's
        `max_pages` pages (a READ is never larger), or of the kernel's
        default of 32 pages when INIT set none."""
        var pages = Int(negotiated.reply.max_pages)
        if pages == 0:
            pages = _DEFAULT_MAX_PAGES
        return ReplyConfig(
            splice_min=SPLICE_MIN, max_data=pages * _page_size(), slots=slots
        )


@fieldwise_init
struct ReplyCounts(Equatable, ImplicitlyCopyable):
    """The data bytes of the READ replies a `ReplyPath` wrote, by the way
    they went."""

    var splice_bytes: Int
    """Spliced into their descriptor."""
    var pread_bytes: Int
    """Written from a buffer: read by `pread`, or drained from a pipe whose
    splice the descriptor refused."""

    def __eq__(self, other: Self) -> Bool:
        return (
            self.splice_bytes == other.splice_bytes
            and self.pread_bytes == other.pread_bytes
        )


struct _Slot(Movable):
    """One pipe, sized at start, and one buffer of the header and
    `max_data` bytes."""

    var read_end: OwnedFd
    var write_end: OwnedFd
    var pipe_buffers: Int
    var buffer: List[UInt8]

    def __init__(
        out self,
        var read_end: OwnedFd,
        var write_end: OwnedFd,
        pipe_buffers: Int,
        var buffer: List[UInt8],
    ):
        self.read_end = read_end^
        self.write_end = write_end^
        self.pipe_buffers = pipe_buffers
        self.buffer = buffer^


struct _Pool(Movable):
    """What every copy of a `ReplyPath` shares."""

    var config: ReplyConfig
    var page: Int
    var pipe_size: Int
    var slots: Slab[_Slot]
    var tokens_read: OwnedFd
    var tokens_write: OwnedFd
    var waiting: Atomic[Int64]
    var splice_bytes: Atomic[Int64]
    var pread_bytes: Atomic[Int64]

    def __init__(
        out self,
        var config: ReplyConfig,
        page: Int,
        pipe_size: Int,
        var slots: Slab[_Slot],
        var tokens_read: OwnedFd,
        var tokens_write: OwnedFd,
    ):
        self.config = config^
        self.page = page
        self.pipe_size = pipe_size
        self.slots = slots^
        self.tokens_read = tokens_read^
        self.tokens_write = tokens_write^
        self.waiting = Atomic[Int64](0)
        self.splice_bytes = Atomic[Int64](0)
        self.pread_bytes = Atomic[Int64](0)


struct ReplyPath(Copyable, Movable):
    """The reply path of READ replies: a fixed pool of slots (a sized pipe
    and a buffer each) and the counts. A copy shares the pool."""

    var _pool: ArcPointer[_Pool]

    def __init__(out self, *, var _pool: ArcPointer[_Pool]):
        self._pool = _pool^

    def __init__(out self, config: ReplyConfig) raises MountError:
        """A reply path for `config`, every slot made at start: a pipe
        sized for the largest reply at the worst offset (or the largest size
        below that the kernel grants, `pipe_size()`) and a buffer.

        Refuses `OUT_OF_RANGE` for `slots` outside 1 to `MAX_SLOTS` or a
        negative `max_data`, and `PIPE` when a pipe cannot be made (EMFILE:
        the process is out of descriptors)."""
        self = ReplyPath._with_pipes[_set_pipe_size](config)

    @staticmethod
    def _with_pipes[
        set_size: def (Int32, Int) thin -> Int64
    ](config: ReplyConfig) raises MountError -> ReplyPath:
        """`ReplyPath(config)`, each pipe's size asked for with `set_size`
        (the kernel's F_SETPIPE_SZ; a test's stand-in)."""
        _need(
            config.slots >= 1
            and config.slots <= MAX_SLOTS
            and config.max_data >= 0,
            MountRefusal.OUT_OF_RANGE,
            "a reply path of "
            + String(config.slots)
            + " slots of "
            + String(config.max_data)
            + " bytes: slots are 1 to "
            + String(MAX_SLOTS)
            + ", bytes 0 or more",
        )
        var page = _page_size()
        # The largest reply at the worst offset: one buffer for the header,
        # and its data straddling one page more than it fills.
        var want = (2 + (config.max_data + page - 1) // page) * page
        var tokens = _made_pipe(False)
        var tokens_read = _read_end(tokens)
        var tokens_write = _write_end(tokens)
        var slots = Slab[_Slot](config.slots)
        var free = List[UInt8](capacity=4 * config.slots)
        var pipe_size = Int.MAX
        for index in range(config.slots):
            var pipe = _made_pipe(True)
            var read_end = _read_end(pipe)
            var write_end = _write_end(pipe)
            var default = Int(
                _checked(
                    _pipe_size(write_end.raw()),
                    MountRefusal.PIPE,
                    "reading the size of a pipe of the reply path",
                )
            )
            var size = _grant[set_size](write_end.raw(), want, default)
            pipe_size = min(pipe_size, size)
            slots.append(
                _Slot(
                    read_end^,
                    write_end^,
                    size // page,
                    List[UInt8](length=OUT_HEADER_LEN + config.max_data, fill=0),
                )
            )
            _put_u32(free, UInt32(index))
        var put = _checked(
            _write(tokens_write.raw(), Span(free)),
            MountRefusal.PIPE,
            "writing the slots of the reply path",
        )
        _need(
            Int(put) == len(free),
            MountRefusal.PIPE,
            "writing the slots of the reply path wrote " + String(put) + " bytes",
        )
        return ReplyPath(
            _pool=ArcPointer(
                _Pool(
                    config.copy(), page, pipe_size, slots^, tokens_read^, tokens_write^
                )
            )
        )

    def config(self) -> ReplyConfig:
        """The configuration."""
        return self._pool[].config.copy()

    def pipe_size(self) -> Int:
        """The bytes the smallest pipe holds: at least the largest reply and
        its header at any offset, unless the kernel refused that size."""
        return self._pool[].pipe_size

    def counts(self) -> ReplyCounts:
        """The data bytes of the replies written so far, by the way they
        went."""
        return ReplyCounts(
            splice_bytes=Int(self._pool[].splice_bytes.load()),
            pread_bytes=Int(self._pool[].pread_bytes.load()),
        )

    def waiting(self) -> Int:
        """The fills waiting for a free slot, or taking one now."""
        return Int(self._pool[].waiting.load())

    def fill(
        self, var replier: Replier, data: Int32, offset: Int, length: Int
    ) raises MountError -> Filled:
        """Reads up to `length` bytes of `data` (a descriptor the caller
        keeps open across the call) at `offset`, for the reply `replier`
        will send: into a slot's pipe behind the reply's header when it is
        spliced, otherwise into its buffer. Fewer bytes are read only where
        `data` ends first. Nothing is written to the descriptor yet. Waits
        while every slot is taken.

        Refuses `OUT_OF_RANGE` for a negative `offset` or a `length` outside
        0 to `max_data`, and `DATA` when `pread` fails; either way the
        replier, dropped, answers EIO, and the slot is free again."""
        var max_data = self._pool[].config.max_data
        _need(
            offset >= 0 and length >= 0 and length <= max_data,
            MountRefusal.OUT_OF_RANGE,
            "a READ of "
            + String(length)
            + " bytes at "
            + String(offset)
            + " is outside a reply path of "
            + String(max_data)
            + " bytes",
        )
        var lease = _Lease.take(self._pool)
        if self._splices(length) and lease.fits(offset, length):
            if lease.splice_in(replier.unique(), data, offset, length):
                return Filled(replier^, lease^, length, True)
            lease.empty_pipe()
        var got = lease.pread_in(data, offset, length)
        return Filled(replier^, lease^, got, False)

    def _splices(self, length: Int) -> Bool:
        """Whether a reply of `length` data bytes is spliced."""
        var min = self._pool[].config.splice_min
        return length > 0 and Bool(min) and length >= min.value()


def _made_pipe(nonblock: Bool) raises MountError -> Int64:
    """A new pipe: its read end in the high 32 bits, its write end in the
    low 32 (`_read_end` and `_write_end` take each)."""
    return _checked(
        _pipe(nonblock), MountRefusal.PIPE, "making a pipe of the reply path"
    )


def _read_end(packed: Int64) -> OwnedFd:
    return OwnedFd((packed >> 32).cast[DType.int32]())


def _write_end(packed: Int64) -> OwnedFd:
    return OwnedFd((packed & 0xFFFFFFFF).cast[DType.int32]())


def _grant[
    set_size: def (Int32, Int) thin -> Int64
](fd: Int32, want: Int, default: Int) -> Int:
    """The size the pipe `fd` of `default` bytes gets when `want` is asked
    for: `want`, or where it is refused half of it, and so on while above
    `default`; `default` when every size is refused."""
    var ask = want
    while ask > default:
        var got = set_size(fd, ask)
        if got > 0:
            return Int(got)
        ask //= 2
    return default


def _slots_for(offset: Int, length: Int, page: Int) -> Int:
    """The pipe buffers a reply of `length` data bytes read from `offset`
    takes: one for the header and one for each page of the data file the
    data touches."""
    if length == 0:
        return 1
    var head = offset % page
    return 1 + (head + length + page - 1) // page


struct _Lease(Movable):
    """The right to one slot, its token taken; dropped, the token goes back
    and the slot is free again."""

    var _pool: ArcPointer[_Pool]
    var _index: Int

    def __init__(out self, pool: ArcPointer[_Pool], index: Int):
        self._pool = ArcPointer[_Pool](copy=pool)
        self._index = index

    @staticmethod
    def take(pool: ArcPointer[_Pool]) raises MountError -> _Lease:
        """A free slot: its token, read from the pool's pipe, where the read
        waits while there is none."""
        _ = pool[].waiting.fetch_add(1)
        var token = List[UInt8](length=4, fill=0)
        var n = _read(pool[].tokens_read.raw(), Span(token))
        _ = pool[].waiting.fetch_sub(1)
        _need(
            n == 4,
            MountRefusal.PIPE,
            "taking a slot of the reply path read " + String(n) + " bytes",
        )
        return _Lease(pool, Int(_u32(Span(token), 0)))

    def fits(self, offset: Int, length: Int) -> Bool:
        """Whether a reply of `length` data bytes from `offset` fits the
        slot's pipe."""
        ref pool = self._pool[]
        return _slots_for(offset, length, pool.page) <= pool.slots[
            self._index
        ].pipe_buffers

    def splice_in(
        self, unique: UInt64, data: Int32, offset: Int, length: Int
    ) raises MountError -> Bool:
        """Writes the header of a reply of `length` data bytes to `unique`
        into the empty pipe, then splices the data behind it: whether all
        of it is there. The data ending first, or a splice that fails, is
        False, with the pipe holding part of a reply."""
        ref slot = self._pool[].slots[self._index]
        var head = OutHeader.success(unique, length).encode()
        var put = _checked(
            _write(slot.write_end.raw(), Span(head)),
            MountRefusal.PIPE,
            "writing a reply's header into a pipe of the reply path",
        )
        _need(
            Int(put) == OUT_HEADER_LEN,
            MountRefusal.PIPE,
            "writing a reply's header into a pipe of the reply path wrote "
            + String(put)
            + " bytes",
        )
        var got = 0
        while got < length:
            var n = _splice(data, offset + got, slot.write_end.raw(), length - got)
            if n <= 0:
                return False
            got += Int(n)
        return True

    def empty_pipe(self):
        """Reads the pipe until it is empty (its read end does not wait)."""
        ref slot = self._pool[].slots[self._index]
        while _read(slot.read_end.raw(), Span(slot.buffer)) > 0:
            pass

    def pread_in(self, data: Int32, offset: Int, length: Int) raises MountError -> Int:
        """`pread`s up to `length` bytes of `data` at `offset` into the
        buffer, behind the header's room, stopping where `data` ends: the
        bytes read. Refuses `DATA` with the errno."""
        ref slot = self._pool[].slots[self._index]
        var got = 0
        while got < length:
            var n = _checked(
                _pread(
                    data,
                    Span(slot.buffer)[OUT_HEADER_LEN + got : OUT_HEADER_LEN + length],
                    offset + got,
                ),
                MountRefusal.DATA,
                "reading "
                + String(length)
                + " bytes at "
                + String(offset)
                + " of descriptor "
                + String(data),
            )
            if n == 0:
                break
            got += Int(n)
        return got

    def commit_buffer(
        self, device: FuseDevice, unique: UInt64, length: Int
    ) raises MountError:
        """Writes the header in front of the `length` bytes in the buffer,
        and the reply in one write."""
        ref slot = self._pool[].slots[self._index]
        var head = OutHeader.success(unique, length).encode()
        for i in range(OUT_HEADER_LEN):
            slot.buffer[i] = head[i]
        device.write_reply(Span(slot.buffer)[0 : OUT_HEADER_LEN + length])
        _ = self._pool[].pread_bytes.fetch_add(Int64(length))

    def commit_spliced(self, device: FuseDevice, length: Int) raises MountError:
        """Splices the reply in the pipe, its header and `length` data
        bytes, into `device` in one call; refused with EINVAL, drains it and
        writes it again. Any other failure, or a short count, empties the
        pipe and refuses `WRITE`."""
        ref slot = self._pool[].slots[self._index]
        var total = OUT_HEADER_LEN + length
        var n = _splice(slot.read_end.raw(), -1, device.raw(), total)
        if n == _EINVAL:
            var drained = _read(slot.read_end.raw(), Span(slot.buffer)[0:total])
            _need(
                Int(drained) == total,
                MountRefusal.PIPE,
                "draining a pipe of the reply path took "
                + String(drained)
                + " of "
                + String(total)
                + " bytes",
            )
            device.write_reply(Span(slot.buffer)[0:total])
            _ = self._pool[].pread_bytes.fetch_add(Int64(length))
            return
        if n != Int64(total):
            self.empty_pipe()
        var what = "splicing a FUSE reply of " + String(total) + " bytes"
        _ = _checked(n, MountRefusal.WRITE, what)
        _need(
            Int(n) == total,
            MountRefusal.WRITE,
            what + " moved " + String(n) + " bytes",
        )
        _ = self._pool[].splice_bytes.fetch_add(Int64(length))

    def __deinit__(deinit self):
        """Gives the slot back: its token, written to the pool's pipe."""
        var token = List[UInt8](capacity=4)
        _put_u32(token, UInt32(self._index))
        _ = _write(self._pool[].tokens_write.raw(), Span(token))


struct Filled(Movable):
    """A READ reply whose bytes are read and not yet sent: `commit` sends
    it, `discard` drops the bytes and gives the replier back. Dropped
    instead, it frees its slot and its replier answers EIO."""

    var _replier: Replier
    var _lease: _Lease
    var _length: Int
    var _spliced: Bool

    def __init__(
        out self, var replier: Replier, var lease: _Lease, length: Int, spliced: Bool
    ):
        self._replier = replier^
        self._lease = lease^
        self._length = length
        self._spliced = spliced

    def length(self) -> Int:
        """The data bytes of the reply: those asked for, or fewer where the
        data ended."""
        return self._length

    def is_spliced(self) -> Bool:
        """Whether the reply goes by splice (its bytes are in a pipe)."""
        return self._spliced

    def commit(deinit self) raises MountError:
        """Sends the reply on the request's own descriptor, once. Refuses
        `WRITE` with the errno when the descriptor refuses it (the request
        is then answered EIO, where the descriptor still takes that)."""
        var replier = self._replier^
        var lease = self._lease^
        if self._spliced:
            lease.commit_spliced(replier._device[], self._length)
        else:
            lease.commit_buffer(replier._device[], replier.unique(), self._length)
        replier^.leave()

    def discard(deinit self) -> Replier:
        """Drops the bytes (the recheck found them no longer good) and gives
        back the replier, unanswered."""
        self._lease.empty_pipe()
        return self._replier^

    def __deinit__(deinit self):
        """Dropped: the pipe is emptied, the slot freed, and the replier
        answers EIO."""
        self._lease.empty_pipe()
