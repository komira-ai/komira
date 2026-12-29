# =============================================================================
# fuse/tests/test_init.mojo — INIT: the flags granted, the flags missing, the
# versions and the limits a session agrees with the kernel.
# =============================================================================
#
# The cases are those of `crates/tsfuse/tests/abi_init.rs` of
# komira-ai/tierstore (SHA-256
# acfb71cc5143f08b415a5262380e74fe6a8f5e3b939627ec0d6a1c4563ee4c59). Each test
# holds that:
#   * a tree mount on a 7.45 kernel that offers every flag is granted exactly
#     the flags it asks for and `INIT_EXT`, and its reply is the golden
#     `fuse_init_out`, field for field;
#   * the flags asked for are the list `tsfuse` asks for, `SPLICE_READ` only
#     for the mount that takes writes;
#   * a flag the kernel did not offer is never granted and is reported
#     missing; `flags2` counts only with `INIT_EXT`;
#   * both sides use the smaller minor version; the readahead is the smaller
#     of the two; `max_pages` is sent only with `MAX_PAGES`; the congestion
#     threshold never exceeds `max_background`;
#   * a kernel below 7.23 is refused `UNSUPPORTED_PROTOCOL`, answered
#     `EPROTO`; one of a newer major is answered with 7.45 alone and the
#     session is not initialised;
#   * the flag set's operations, and the names it writes;
#   * an INIT frame parsed, negotiated and answered has a reply of 80 bytes
#     that decodes back to the negotiated reply.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from fuse import (
    Errno,
    FuseRefusal,
    InHeader,
    InitConfig,
    InitFlags,
    InitIn,
    InitOut,
    MountKind,
    Negotiated,
    OutHeader,
    parse_operation,
    parse_request,
)


comptime EVERYTHING: UInt64 = 0x07FF_FFFF_FFFF
"""Every flag bit the pinned header defines, as a 7.45 kernel offers them
(passthrough, writeback cache and io_uring among them)."""


def _init_in(minor: UInt32, flags: UInt64, max_readahead: UInt32) -> InitIn:
    return InitIn(
        major=7,
        minor=minor,
        max_readahead=max_readahead,
        flags=UInt32(flags & 0xFFFF_FFFF),
        flags2=UInt32(flags >> 32),
    )


def _accepted(config: InitConfig, init: InitIn) raises -> Negotiated:
    var outcome = config.negotiate(init)
    assert_true(outcome.accepted())
    var terms = outcome.terms.value()
    assert_true(outcome.reply == terms.reply)
    return terms


def test_a_tree_mount_on_a_7_45_kernel_gets_exactly_its_flags() raises:
    var n = _accepted(InitConfig.tree(), _init_in(45, EVERYTHING, 131_072))
    var want = MountKind.TREE.required().union(InitFlags.INIT_EXT)
    assert_true(n.granted == want)
    assert_true(n.missing.is_empty())
    assert_true(n.offered == InitFlags(EVERYTHING))
    assert_equal(n.minor, 45)
    var golden = InitOut(
        major=7,
        minor=45,
        max_readahead=131_072,
        flags=want.low(),
        max_background=1024,
        congestion_threshold=768,
        max_write=4096,
        time_gran=1,
        max_pages=256,
        flags2=0x80,  # HAS_RESEND, bit 39
    )
    assert_true(n.reply == golden)
    # No passthrough (37), writeback cache (16), io_uring (41) or other bit
    # beyond the list.
    var refused: List[Int] = [16, 20, 29, 37, 41, 42]
    for i in range(len(refused)):
        var bit = InitFlags(UInt64(1) << UInt64(refused[i]))
        assert_false(n.granted.contains(bit), String(refused[i]))


def test_the_flags_asked_for_are_tsfuses_list() raises:
    assert_equal(
        String(MountKind.TREE.required()),
        "ASYNC_READ | SPLICE_WRITE | DO_READDIRPLUS | READDIRPLUS_AUTO |"
        " NO_OPEN_SUPPORT | PARALLEL_DIROPS | MAX_PAGES | CACHE_SYMLINKS |"
        " NO_OPENDIR_SUPPORT | HAS_RESEND",
    )
    assert_true(
        MountKind.PUT.required().difference(MountKind.TREE.required())
        == InitFlags.SPLICE_READ
    )
    assert_false(MountKind.TREE.required().contains(InitFlags.SPLICE_READ))
    assert_equal(
        String(InitFlags.SPLICE_READ.union(InitFlags.INIT_EXT)),
        "SPLICE_READ | INIT_EXT",
    )
    assert_true(MountKind.TREE == MountKind.TREE)
    assert_false(MountKind.TREE == MountKind.PUT)


def test_the_put_mount_also_gets_splice_read_and_a_larger_max_write() raises:
    var n = _accepted(InitConfig.put(), _init_in(45, EVERYTHING, 131_072))
    assert_true(n.granted.contains(InitFlags.SPLICE_READ))
    assert_true(
        n.granted == MountKind.PUT.required().union(InitFlags.INIT_EXT)
    )
    assert_equal(n.reply.max_write, 1024 * 1024)
    assert_equal(n.reply.max_pages, 256)
    assert_true(InitConfig.put().kind == MountKind.PUT)
    assert_true(InitConfig.tree().kind == MountKind.TREE)


def test_a_flag_the_kernel_did_not_offer_is_never_granted_and_is_missing() raises:
    var n = _accepted(
        InitConfig.tree(), _init_in(45, InitFlags.ASYNC_READ.bits, 131_072)
    )
    assert_true(n.granted == InitFlags.ASYNC_READ)
    assert_true(
        n.missing == MountKind.TREE.required().difference(InitFlags.ASYNC_READ)
    )
    assert_equal(n.reply.flags, 1)
    assert_equal(n.reply.flags2, 0)
    # Without MAX_PAGES no max_pages is sent.
    assert_equal(n.reply.max_pages, 0)


def test_flags2_counts_only_with_init_ext() raises:
    # HAS_RESEND offered in flags2, but INIT_EXT absent: the kernel did not
    # send flags2.
    var init = _init_in(45, InitFlags.ASYNC_READ.bits, 131_072)
    init.flags2 = InitFlags.HAS_RESEND.high()
    assert_true(InitFlags.offered(init) == InitFlags.ASYNC_READ)
    var n = _accepted(InitConfig.tree(), init)
    assert_true(n.missing.contains(InitFlags.HAS_RESEND))
    assert_equal(n.reply.flags2, 0)
    assert_false(n.granted.contains(InitFlags.INIT_EXT))
    # With INIT_EXT, HAS_RESEND is granted, and INIT_EXT is answered so the
    # kernel reads it.
    var offer = InitFlags.ASYNC_READ.union(InitFlags.INIT_EXT).union(
        InitFlags.HAS_RESEND
    )
    var m = _accepted(InitConfig.tree(), _init_in(45, offer.bits, 131_072))
    assert_true(m.granted == offer)
    assert_equal(m.reply.flags, 1 | (1 << 30))
    assert_equal(m.reply.flags2, 0x80)


def test_both_sides_use_the_smaller_minor_version() raises:
    var kernel: List[UInt32] = [23, 31, 39, 45, 46, 99]
    var both: List[UInt32] = [23, 31, 39, 45, 45, 45]
    for i in range(len(kernel)):
        var n = _accepted(
            InitConfig.tree(), _init_in(kernel[i], EVERYTHING, 131_072)
        )
        assert_equal(n.minor, both[i], String(kernel[i]))
        assert_equal(n.reply.minor, both[i], String(kernel[i]))


def test_readahead_is_the_smaller_of_ours_and_the_kernels() raises:
    var tree = InitConfig.tree()
    assert_equal(
        _accepted(tree, _init_in(45, 0, 65_536)).reply.max_readahead, 65_536
    )
    assert_equal(
        _accepted(tree, _init_in(45, 0, 1 << 20)).reply.max_readahead, 131_072
    )
    assert_equal(_accepted(tree, _init_in(45, 0, 0)).reply.max_readahead, 0)


def test_the_congestion_threshold_never_exceeds_max_background() raises:
    var config = InitConfig.tree()
    config.max_background = 10
    config.congestion_threshold = 50
    var n = _accepted(config, _init_in(45, 0, 0))
    assert_equal(n.reply.max_background, 10)
    assert_equal(n.reply.congestion_threshold, 10)


def _refusal(major: UInt32, minor: UInt32) -> String:
    var init = _init_in(minor, EVERYTHING, 131_072)
    init.major = major
    try:
        _ = InitConfig.tree().negotiate(init)
    except e:
        if not (e.errno() == Errno.EPROTO):
            return "not EPROTO"
        return String(e.refusal) + ": " + e.message
    return "accepted"


def test_a_kernel_older_than_7_23_is_refused_with_eproto() raises:
    var majors: List[UInt32] = [7, 7, 6, 0]
    var minors: List[UInt32] = [22, 0, 45, 0]
    for i in range(len(majors)):
        assert_equal(
            _refusal(majors[i], minors[i]),
            "UNSUPPORTED_PROTOCOL: FUSE kernel protocol "
            + String(majors[i])
            + "."
            + String(minors[i])
            + " is older than the 7.23 this package needs",
        )
    assert_equal(_refusal(7, 23), "accepted")
    assert_false(
        FuseRefusal.UNSUPPORTED_PROTOCOL == FuseRefusal.UNIMPLEMENTED_OPCODE
    )


def test_a_kernel_of_a_newer_major_is_answered_with_our_version_only() raises:
    var init = _init_in(0, EVERYTHING, 131_072)
    init.major = 8
    var outcome = InitConfig.put().negotiate(init)
    assert_false(outcome.accepted())
    assert_true(outcome.reply == InitOut(major=7, minor=45))


def test_init_flags_set_operations_and_names() raises:
    var a = InitFlags.ASYNC_READ
    var r = InitFlags.HAS_RESEND
    assert_true(a.union(r).contains(a) and a.union(r).contains(r))
    assert_false(a.contains(r))
    assert_true(a.union(r).intersection(r) == r)
    assert_true(a.union(r).difference(a) == r)
    assert_true(InitFlags.EMPTY.is_empty())
    assert_false(a.is_empty())
    assert_equal(r.low(), 0)
    assert_equal(r.high(), 0x80)
    assert_equal(a.low(), 1)
    assert_equal(String(InitFlags.EMPTY), "0x0")
    assert_equal(String(a.union(r)), "ASYNC_READ | HAS_RESEND")
    assert_equal(
        String(a.union(InitFlags((1 << 2) | (1 << 36)))),
        "ASYNC_READ | 0x1000000004",
    )
    assert_equal(
        String(InitFlags.PASSTHROUGH.union(InitFlags(1 << 2))),
        "PASSTHROUGH | 0x4",
    )
    assert_equal(String(InitFlags(1 << 16)), "0x10000")
    var named = (
        MountKind.PUT.required()
        .union(InitFlags.INIT_EXT)
        .union(InitFlags.PASSTHROUGH)
        .union(InitFlags.OVER_IO_URING)
    )
    assert_equal(
        String(named),
        "ASYNC_READ | SPLICE_WRITE | SPLICE_READ | DO_READDIRPLUS |"
        " READDIRPLUS_AUTO | NO_OPEN_SUPPORT | PARALLEL_DIROPS | MAX_PAGES |"
        " CACHE_SYMLINKS | NO_OPENDIR_SUPPORT | INIT_EXT | PASSTHROUGH |"
        " HAS_RESEND | OVER_IO_URING",
    )
    assert_equal(String(InitFlags(UInt64(1) << 63)), "0x8000000000000000")


def test_an_init_frame_is_parsed_negotiated_and_answered() raises:
    var offer = _init_in(45, EVERYTHING, 131_072)
    var frame = InHeader(
        len=UInt32(InHeader.SIZE + InitIn.SIZE), opcode=26, unique=1
    ).encode()
    offer.encode_into(frame)
    var init = parse_operation(parse_request(Span(frame))).init_in()
    assert_true(init == offer)
    var outcome = InitConfig.tree().negotiate(init)
    assert_true(outcome.accepted())
    var reply = OutHeader.success(1, InitOut.SIZE).encode()
    outcome.reply.encode_into(reply)
    assert_equal(len(reply), 80)
    var header = OutHeader.decode(Span(reply))
    assert_equal(header.len, 80)
    assert_equal(header.error, 0)
    assert_equal(header.unique, 1)
    assert_true(InitOut.decode(Span(reply)[16:]) == outcome.reply)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
