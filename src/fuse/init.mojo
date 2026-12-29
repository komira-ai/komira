# =============================================================================
# fuse/init.mojo — INIT: the flags and limits a session agrees with the
# kernel.
# =============================================================================
#
# The rules are `tsfuse`'s (`crates/tsfuse/src/abi/init.rs` of
# komira-ai/tierstore). A session asks for the flags of its mount kind and is
# granted those the kernel offered: it never assumes a flag the kernel did not
# offer, and it reports the flags it asks for that the kernel lacks, so the
# session can say what runs without them. `FUSE_INIT_EXT` is answered when
# offered, so the kernel reads the high flags. Both sides use the smaller
# minor version. A kernel of a newer major version is answered with this
# package's version only, and sends INIT again; one older than 7.23 is
# refused `UNSUPPORTED_PROTOCOL` (answered `EPROTO`).
# =============================================================================

from fuse.abi import KERNEL_MINOR_VERSION, KERNEL_VERSION, MIN_KERNEL_MINOR
from fuse.args_node import InitIn
from fuse.error import FuseError, FuseRefusal
from fuse.replies import InitOut


@fieldwise_init
struct InitFlags(Equatable, ImplicitlyCopyable, Writable):
    """A set of `FUSE_*` INIT flags: the low 32 bits travel in `flags`, the
    high 32 in `flags2` (with `INIT_EXT`). It writes the named flags in bit
    order, then any other bits in hex: `ASYNC_READ | HAS_RESEND | 0x4`."""

    var bits: UInt64
    """The flags, bit `n` for the `fuse.h` flag `1 << n`."""

    comptime EMPTY = InitFlags(0)
    """No flag."""
    comptime ASYNC_READ = InitFlags(1 << 0)
    """`FUSE_ASYNC_READ`: the READs of a readahead are background requests,
    several in flight."""
    comptime SPLICE_WRITE = InitFlags(1 << 7)
    """`FUSE_SPLICE_WRITE`: replies may be spliced into the device."""
    comptime SPLICE_READ = InitFlags(1 << 9)
    """`FUSE_SPLICE_READ`: requests may be spliced out of the device."""
    comptime DO_READDIRPLUS = InitFlags(1 << 13)
    """`FUSE_DO_READDIRPLUS`: the kernel sends READDIRPLUS."""
    comptime READDIRPLUS_AUTO = InitFlags(1 << 14)
    """`FUSE_READDIRPLUS_AUTO`: the kernel chooses READDIRPLUS or READDIR."""
    comptime NO_OPEN_SUPPORT = InitFlags(1 << 17)
    """`FUSE_NO_OPEN_SUPPORT`: an OPEN answered `ENOSYS` is not sent
    again."""
    comptime PARALLEL_DIROPS = InitFlags(1 << 18)
    """`FUSE_PARALLEL_DIROPS`: LOOKUP and READDIR of one directory run in
    parallel."""
    comptime MAX_PAGES = InitFlags(1 << 22)
    """`FUSE_MAX_PAGES`: the reply's `max_pages` sets the largest
    request."""
    comptime CACHE_SYMLINKS = InitFlags(1 << 23)
    """`FUSE_CACHE_SYMLINKS`: READLINK replies are cached."""
    comptime NO_OPENDIR_SUPPORT = InitFlags(1 << 24)
    """`FUSE_NO_OPENDIR_SUPPORT`: an OPENDIR answered `ENOSYS` is not sent
    again."""
    comptime INIT_EXT = InitFlags(1 << 30)
    """`FUSE_INIT_EXT`: the INIT messages carry `flags2`."""
    comptime PASSTHROUGH = InitFlags(1 << 37)
    """`FUSE_PASSTHROUGH`: opens may be answered `FOPEN_PASSTHROUGH`. Never
    asked for; named so that a server taking over a connection can tell."""
    comptime HAS_RESEND = InitFlags(1 << 39)
    """`FUSE_HAS_RESEND`: the kernel resends pending requests on
    `FUSE_NOTIFY_RESEND`, marked with `UNIQUE_RESEND`."""
    comptime OVER_IO_URING = InitFlags(1 << 41)
    """`FUSE_OVER_IO_URING`: requests through io_uring. Never asked for;
    named so that a session can tell the kernel offers it."""

    @staticmethod
    def offered(init: InitIn) -> InitFlags:
        """The flags of an INIT request: `flags2` counts only when `flags`
        has `INIT_EXT`."""
        var low = InitFlags(UInt64(init.flags))
        if low.contains(InitFlags.INIT_EXT):
            return InitFlags(low.bits | (UInt64(init.flags2) << 32))
        return low

    def contains(self, other: Self) -> Bool:
        """Whether every flag of `other` is in `self`."""
        return (self.bits & other.bits) == other.bits

    def union(self, other: Self) -> Self:
        """The flags in `self` or `other`."""
        return InitFlags(self.bits | other.bits)

    def intersection(self, other: Self) -> Self:
        """The flags in both."""
        return InitFlags(self.bits & other.bits)

    def difference(self, other: Self) -> Self:
        """The flags of `self` not in `other`."""
        return InitFlags(self.bits & ~other.bits)

    def is_empty(self) -> Bool:
        """Whether no flag is set."""
        return self.bits == 0

    def low(self) -> UInt32:
        """The low 32 bits, as `flags`."""
        return UInt32(self.bits & 0xFFFF_FFFF)

    def high(self) -> UInt32:
        """The high 32 bits, as `flags2`."""
        return UInt32(self.bits >> 32)

    def __eq__(self, other: Self) -> Bool:
        return self.bits == other.bits

    def write_to(self, mut writer: Some[Writer]):
        var rest = self
        var first = True
        for bit in range(64):
            var flag = InitFlags(UInt64(1) << UInt64(bit))
            var name = _flag_name(bit)
            if self.contains(flag) and name.byte_length() > 0:
                if not first:
                    writer.write(" | ")
                writer.write(name)
                first = False
                rest = rest.difference(flag)
        if not rest.is_empty() or first:
            if not first:
                writer.write(" | ")
            writer.write(hex(rest.bits))


def _flag_name(bit: Int) -> StaticString:
    """The `fuse.h` name of a flag this package names, or empty."""
    if bit == 0:
        return "ASYNC_READ"
    if bit == 7:
        return "SPLICE_WRITE"
    if bit == 9:
        return "SPLICE_READ"
    if bit == 13:
        return "DO_READDIRPLUS"
    if bit == 14:
        return "READDIRPLUS_AUTO"
    if bit == 17:
        return "NO_OPEN_SUPPORT"
    if bit == 18:
        return "PARALLEL_DIROPS"
    if bit == 22:
        return "MAX_PAGES"
    if bit == 23:
        return "CACHE_SYMLINKS"
    if bit == 24:
        return "NO_OPENDIR_SUPPORT"
    if bit == 30:
        return "INIT_EXT"
    if bit == 37:
        return "PASSTHROUGH"
    if bit == 39:
        return "HAS_RESEND"
    if bit == 41:
        return "OVER_IO_URING"
    return ""


@fieldwise_init
struct MountKind(Equatable, ImplicitlyCopyable):
    """The kind of mount a session serves: `TREE` (read-only) or `PUT` (a
    directory that takes writes). It decides the flags asked for."""

    var _value: Int

    comptime TREE = MountKind(0)
    """A read-only tree."""
    comptime PUT = MountKind(1)
    """A directory that takes writes."""

    def required(self) -> InitFlags:
        """The flags this kind asks for: `ASYNC_READ`, `PARALLEL_DIROPS`,
        `MAX_PAGES`, `DO_READDIRPLUS`, `READDIRPLUS_AUTO`, `CACHE_SYMLINKS`,
        `SPLICE_WRITE`, `HAS_RESEND`, `NO_OPEN_SUPPORT`,
        `NO_OPENDIR_SUPPORT`, and for `PUT` also `SPLICE_READ`."""
        var tree = (
            InitFlags.ASYNC_READ.union(InitFlags.PARALLEL_DIROPS)
            .union(InitFlags.MAX_PAGES)
            .union(InitFlags.DO_READDIRPLUS)
            .union(InitFlags.READDIRPLUS_AUTO)
            .union(InitFlags.CACHE_SYMLINKS)
            .union(InitFlags.SPLICE_WRITE)
            .union(InitFlags.HAS_RESEND)
            .union(InitFlags.NO_OPEN_SUPPORT)
            .union(InitFlags.NO_OPENDIR_SUPPORT)
        )
        if self._value == 1:
            return tree.union(InitFlags.SPLICE_READ)
        return tree

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value


@fieldwise_init
struct InitConfig(ImplicitlyCopyable):
    """The limits a session asks for at INIT. The kernel lowers some of them
    (`max_readahead` to its offer, `max_pages` to its `max_pages_limit`
    sysctl); it keeps `max_write` (at least 4096), so a reader's buffer must
    hold 80 bytes more than `max_write`. The reply carries what was asked."""

    var kind: MountKind
    """The kind of mount."""
    var max_readahead: UInt32
    """The readahead limit, bytes; answered as the smaller of this and the
    kernel's offer."""
    var max_write: UInt32
    """The largest WRITE, bytes."""
    var max_pages: UInt16
    """The largest request, pages; sent with `MAX_PAGES` only."""
    var max_background: UInt16
    """The most background requests (readahead, async reads) in flight."""
    var congestion_threshold: UInt16
    """The background requests at which the kernel marks the connection
    congested; answered as at most `max_background`."""
    var time_gran: UInt32
    """The time granularity of the attributes, nanoseconds."""

    @staticmethod
    def tree() -> InitConfig:
        """A read-only tree: `max_write` 4096 (a reader's buffer stays
        small), requests of up to 256 pages (1 MiB), readahead 128 KiB, and
        1024 background requests with a congestion threshold of 768."""
        return InitConfig(
            kind=MountKind.TREE,
            max_readahead=128 * 1024,
            max_write=4096,
            max_pages=256,
            max_background=1024,
            congestion_threshold=768,
            time_gran=1,
        )

    @staticmethod
    def put() -> InitConfig:
        """A directory that takes writes: as `tree()`, with a `max_write` of
        1 MiB."""
        var config = InitConfig.tree()
        config.kind = MountKind.PUT
        config.max_write = 1024 * 1024
        return config

    def negotiate(self, init: InitIn) raises FuseError -> InitOutcome:
        """The reply to `init` and the terms it sets. Refuses
        `UNSUPPORTED_PROTOCOL` for a kernel below 7.23."""
        if init.major > KERNEL_VERSION:
            return InitOutcome(
                InitOut(major=KERNEL_VERSION, minor=KERNEL_MINOR_VERSION),
                None,
            )
        if init.major < KERNEL_VERSION or init.minor < MIN_KERNEL_MINOR:
            raise FuseError(
                FuseRefusal.UNSUPPORTED_PROTOCOL,
                "FUSE kernel protocol "
                + String(init.major)
                + "."
                + String(init.minor)
                + " is older than the "
                + String(KERNEL_VERSION)
                + "."
                + String(MIN_KERNEL_MINOR)
                + " this package needs",
            )
        var offered = InitFlags.offered(init)
        var required = self.kind.required()
        var granted = required.intersection(offered)
        if offered.contains(InitFlags.INIT_EXT):
            granted = granted.union(InitFlags.INIT_EXT)
        var max_pages = UInt16(0)
        if granted.contains(InitFlags.MAX_PAGES):
            max_pages = self.max_pages
        var reply = InitOut(
            major=KERNEL_VERSION,
            minor=min(init.minor, KERNEL_MINOR_VERSION),
            max_readahead=min(self.max_readahead, init.max_readahead),
            flags=granted.low(),
            max_background=self.max_background,
            congestion_threshold=min(
                self.congestion_threshold, self.max_background
            ),
            max_write=self.max_write,
            time_gran=self.time_gran,
            max_pages=max_pages,
            flags2=granted.high(),
        )
        return InitOutcome(
            reply,
            Negotiated(
                minor=reply.minor,
                offered=offered,
                granted=granted,
                missing=required.difference(offered),
                reply=reply,
            ),
        )


@fieldwise_init
struct Negotiated(ImplicitlyCopyable):
    """The terms a session was initialised with."""

    var minor: UInt32
    """The minor version both sides use."""
    var offered: InitFlags
    """The flags the kernel offered."""
    var granted: InitFlags
    """The flags granted: those asked for and offered, and `INIT_EXT` if
    offered."""
    var missing: InitFlags
    """The flags asked for that the kernel did not offer: the session runs
    without them."""
    var reply: InitOut
    """The reply."""


@fieldwise_init
struct InitOutcome(Copyable, Movable):
    """What an INIT came to: `reply` is written either way. `terms` holds
    the terms when the session is initialised; it is empty when the kernel's
    major version is newer, and `reply` (this package's version only) asks
    the kernel for an INIT of it."""

    var reply: InitOut
    """The reply to write."""
    var terms: Optional[Negotiated]
    """The terms, or none while the kernel is asked for another INIT."""

    def accepted(self) -> Bool:
        """Whether the session is initialised."""
        return Bool(self.terms)
