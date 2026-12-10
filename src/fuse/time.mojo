# =============================================================================
# fuse/time.mojo — a point in time as FUSE carries it.
# =============================================================================
#
# `fuse_attr` and `fuse_setattr_in` carry a time as seconds since the epoch in
# a `u64` (an `i64` as its two's complement) and nanoseconds in a `u32`. A
# time before the epoch is the whole seconds rounded towards negative infinity
# plus the nanoseconds after them: 1.2 s before the epoch is
# `(-2, 800_000_000)`, as `tsfuse`'s `Timestamp` writes it
# (`crates/tsfuse/src/abi/time.rs` of komira-ai/tierstore).
# =============================================================================


@fieldwise_init
struct Timestamp(Equatable, ImplicitlyCopyable):
    """Whole seconds since the epoch (negative before it) and the nanoseconds
    after them."""

    var secs: Int64
    """Whole seconds since the epoch, rounded towards negative infinity."""
    var nsecs: UInt32
    """Nanoseconds after `secs`; below 1e9 for a time the kernel shows."""

    @staticmethod
    def from_wire(secs: UInt64, nsecs: UInt32) -> Timestamp:
        """The time of the wire fields: `secs` is an `i64` sent as its two's
        complement."""
        return Timestamp(secs.cast[DType.int64](), nsecs)

    def wire_secs(self) -> UInt64:
        """The seconds as the wire's `u64`: the two's complement of a
        negative time."""
        return self.secs.cast[DType.uint64]()

    def __eq__(self, other: Self) -> Bool:
        if self.secs != other.secs:
            return False
        return self.nsecs == other.nsecs

