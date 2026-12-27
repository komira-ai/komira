# =============================================================================
# src/crypto/tests/test_md5_kat.mojo — the known-answer gate for the
#   EVP-backed streaming `Md5` (`hash.mojo`).
# =============================================================================
#
# WHAT MD5 IS FOR HERE: a checksum a protocol demands (S3's Content-MD5 header
# and the ETag of a single-part object), computed over whole object bodies that
# arrive in pieces. So this gate holds two things: the digest is MD5's, bit for
# bit, and how the bytes are cut into `update` calls never changes it.
#
# THE ROWS
#   (1) the RFC 1321 test suite (appendix A.5), all seven messages.
#   (2) split updates equal one update: every RFC 1321 message, and inputs of
#       55, 56, 63, 64, 65, 119, 120, 127 and 128 bytes (the lengths where MD5's
#       padding moves to a second block, and one and two whole blocks), each
#       cut at EVERY split point into two updates, fed one byte at a time, and
#       fed with empty updates between the bytes — all equal to the known
#       answer and to the single update.
#   (3) one million 'a', and an input of 1,000,003 bytes streamed in irregular
#       chunks that straddle the 64-byte block boundary, and with a fork taken
#       midway.
#   (4) the streaming contract: finalize is idempotent, absorbing after a
#       finalize continues the message, fork is independent, reset returns to
#       the empty digest, and `Md5` reports the MD5 sizes (16-byte digest,
#       64-byte block).
#
# PROVENANCE OF EVERY EXPECTED VALUE
#   * (1): copied from RFC 1321, appendix A.5 ("Test suite").
#   * one million 'a': the widely published MD5 of that message; no RFC gives
#     it, so it rests on GNU coreutils `md5sum` (an implementation independent
#     of AWS-LC), which agrees.
#   * the 55..128-byte and the 1,000,003-byte inputs: byte i = i mod 251; the
#     answers are GNU coreutils `md5sum` over a file of those bytes.
#
# Hermetic: no files, no network.
# =============================================================================

from std.testing import assert_equal, assert_false

from crypto import Md5, hex_lower


# -----------------------------------------------------------------------------
# helpers
# -----------------------------------------------------------------------------


def _hex(d: Array[UInt8, 16]) -> String:
    return hex_lower(Span(d))


def _bytes_of(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var src = s.as_bytes()
    for i in range(len(src)):
        out.append(src[i])
    return out^


def _pattern(n: Int) -> List[UInt8]:
    """Byte i = i mod 251 — a prime period, so no two 64-byte blocks repeat
    in phase and a chunk-boundary bug cannot hide behind identical blocks."""
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8(i % 251))
    return out^


def _one_update(data: Span[UInt8, _]) -> Array[UInt8, 16]:
    var h = Md5()
    h.update(data)
    var d = Array[UInt8, 16](fill=0)
    h.finalize_into(d)
    return d^


def _rfc1321_suite() -> List[Tuple[String, String]]:
    var v = List[Tuple[String, String]]()
    v.append((String(""), String("d41d8cd98f00b204e9800998ecf8427e")))
    v.append((String("a"), String("0cc175b9c0f1b6a831c399e269772661")))
    v.append((String("abc"), String("900150983cd24fb0d6963f7d28e17f72")))
    v.append(
        (String("message digest"), String("f96b697d7cb7938d525a2f31aaf161d0"))
    )
    v.append(
        (
            String("abcdefghijklmnopqrstuvwxyz"),
            String("c3fcd3d76192e4007dfb496cca67e13b"),
        )
    )
    v.append(
        (
            String(
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
            ),
            String("d174ab98d277d9f5a5611c2c9f419d9f"),
        )
    )
    v.append(
        (
            String(
                "1234567890123456789012345678901234567890"
                "1234567890123456789012345678901234567890"
            ),
            String("57edf4a22be3c955ac49da2e2107b67a"),
        )
    )
    return v^


def _padding_boundaries() -> List[Tuple[Int, String]]:
    var v = List[Tuple[Int, String]]()
    v.append((55, String("6912ee65fff2d9f9ce2508cddf8bcda0")))
    v.append((56, String("51fdd1acda72405dfdfa03fcb85896d7")))
    v.append((63, String("48a6295221902e8e0938f773a7185e72")))
    v.append((64, String("b2d3f56bc197fd985d5965079b5e7148")))
    v.append((65, String("8bd7053801c768420faf816fadba971c")))
    v.append((119, String("1c772251899a7ff007400b888d6b2042")))
    v.append((120, String("b7ba1efc6022e9ed272f00b8831e26e6")))
    v.append((127, String("8402b21e7bc7906493bae0dac017f1f9")))
    v.append((128, String("37eff01866ba3f538421b30b7cbefcac")))
    return v^


def _assert_every_split(
    data: Span[UInt8, _], expected: String, label: String
) raises:
    """Every way of cutting `data` into two updates, one byte per update, and
    one byte per update with an empty update before each, gives `expected`."""
    var n = len(data)
    assert_equal(
        _hex(_one_update(data)), expected, String("one update: ") + label
    )
    for k in range(n + 1):
        var h = Md5()
        h.update(data[0:k])
        h.update(data[k:n])
        var d = Array[UInt8, 16](fill=0)
        h.finalize_into(d)
        assert_equal(
            _hex(d),
            expected,
            String("split at ") + String(k) + String(": ") + label,
        )
    var bytewise = Md5()
    var with_empties = Md5()
    var nothing = List[UInt8]()
    for i in range(n):
        bytewise.update(data[i : i + 1])
        with_empties.update(nothing)
        with_empties.update(data[i : i + 1])
    with_empties.update(nothing)
    var d1 = Array[UInt8, 16](fill=0)
    var d2 = Array[UInt8, 16](fill=0)
    bytewise.finalize_into(d1)
    with_empties.finalize_into(d2)
    assert_equal(_hex(d1), expected, String("one byte per update: ") + label)
    assert_equal(
        _hex(d2), expected, String("empty updates between bytes: ") + label
    )


# -----------------------------------------------------------------------------
# (1) RFC 1321, appendix A.5.
# -----------------------------------------------------------------------------


def test_rfc1321_suite() raises:
    var v = _rfc1321_suite()
    assert_equal(len(v), 7, "RFC 1321 A.5 lists seven messages")
    for i in range(len(v)):
        ref entry = v[i]
        var data = _bytes_of(entry[0])
        assert_equal(
            _hex(_one_update(data)),
            entry[1],
            String("RFC 1321 A.5 message ") + String(i),
        )
    print("  test_rfc1321_suite: PASS (7 messages)")


# -----------------------------------------------------------------------------
# (2) split updates equal one update.
# -----------------------------------------------------------------------------


def test_rfc1321_split_updates_equal_one_update() raises:
    var v = _rfc1321_suite()
    for i in range(len(v)):
        ref entry = v[i]
        var data = _bytes_of(entry[0])
        _assert_every_split(
            data, entry[1], String("RFC 1321 A.5 message ") + String(i)
        )
    print("  test_rfc1321_split_updates_equal_one_update: PASS")


def test_padding_boundary_split_updates_equal_one_update() raises:
    var v = _padding_boundaries()
    for i in range(len(v)):
        ref entry = v[i]
        var data = _pattern(entry[0])
        _assert_every_split(
            data, entry[1], String(entry[0]) + String(" bytes of i mod 251")
        )
    print("  test_padding_boundary_split_updates_equal_one_update: PASS")


# -----------------------------------------------------------------------------
# (3) long inputs.
# -----------------------------------------------------------------------------

comptime _LONG_LEN: Int = 1_000_003
comptime _LONG_MD5: String = "c767382bbc15b14aff5ccfad14bdd82e"


def test_one_million_a() raises:
    var million_a = List[UInt8](capacity=1_000_000)
    for _i in range(1_000_000):
        million_a.append(UInt8(0x61))
    assert_equal(
        _hex(_one_update(million_a)),
        String("7707d6ae4e027c70eea2a935c2296f21"),
        "one million 'a'",
    )
    print("  test_one_million_a: PASS")


def test_long_input_irregular_chunks_and_fork() raises:
    var buf = _pattern(_LONG_LEN)
    assert_equal(
        _hex(_one_update(buf)), String(_LONG_MD5), "one update of 1,000,003"
    )

    # Chunk sizes that land on, just before and just after the 64-byte block
    # boundary, and far across it.
    var sizes = List[Int]()
    sizes.append(1)
    sizes.append(63)
    sizes.append(64)
    sizes.append(65)
    sizes.append(4095)
    sizes.append(65537)
    var h = Md5()
    var at = 0
    var n = 0
    while at < len(buf):
        var end = at + sizes[n % len(sizes)]
        if end > len(buf):
            end = len(buf)
        h.update(Span(buf)[at:end])
        at = end
        n += 1
    var streamed = Array[UInt8, 16](fill=0)
    h.finalize_into(streamed)
    assert_equal(
        _hex(streamed),
        String(_LONG_MD5),
        "streamed in irregular chunks straddling block boundaries",
    )

    # A fork taken midway finishes to the same answer as the original.
    var half = len(buf) // 2 + 13
    var h1 = Md5()
    h1.update(Span(buf)[0:half])
    var h2 = h1.fork()
    h1.update(Span(buf)[half : len(buf)])
    h2.update(Span(buf)[half : len(buf)])
    var d1 = Array[UInt8, 16](fill=0)
    var d2 = Array[UInt8, 16](fill=0)
    h1.finalize_into(d1)
    h2.finalize_into(d2)
    assert_equal(_hex(d1), String(_LONG_MD5), "the original after a fork")
    assert_equal(_hex(d2), String(_LONG_MD5), "the fork, finished apart")
    print("  test_long_input_irregular_chunks_and_fork: PASS")


# -----------------------------------------------------------------------------
# (4) the streaming contract.
# -----------------------------------------------------------------------------


def test_streaming_contract() raises:
    assert_equal(Md5.OUTPUT_SIZE, 16, "an MD5 digest is 16 bytes")
    assert_equal(Md5.BLOCK_SIZE, 64, "an MD5 block is 64 bytes")

    var ab = _bytes_of(String("ab"))
    var c = _bytes_of(String("c"))
    var more = _bytes_of(String("more"))
    var h = Md5()
    h.update(ab)
    var once = Array[UInt8, 16](fill=0)
    var twice = Array[UInt8, 16](fill=0)
    h.finalize_into(once)
    h.finalize_into(twice)
    assert_equal(_hex(once), _hex(twice), "finalize is idempotent")

    # Keep absorbing after a finalize: 'ab' + 'c' is 'abc'.
    h.update(c)
    var abc = Array[UInt8, 16](fill=0)
    h.finalize_into(abc)
    assert_equal(
        _hex(abc),
        String("900150983cd24fb0d6963f7d28e17f72"),
        "a finalize does not consume the running state",
    )

    var f = h.fork()
    h.update(more)
    var forked = Array[UInt8, 16](fill=0)
    f.finalize_into(forked)
    assert_equal(
        _hex(forked),
        String("900150983cd24fb0d6963f7d28e17f72"),
        "a fork does not see what the original absorbed after it",
    )
    var extended = Array[UInt8, 16](fill=0)
    h.finalize_into(extended)
    assert_false(_hex(extended) == _hex(forked), "and the original moved on")

    h.reset()
    var empty = Array[UInt8, 16](fill=0)
    h.finalize_into(empty)
    assert_equal(
        _hex(empty),
        String("d41d8cd98f00b204e9800998ecf8427e"),
        "reset returns to the empty-message state",
    )
    var a = _bytes_of(String("a"))
    h.update(a)
    var after_reset = Array[UInt8, 16](fill=0)
    h.finalize_into(after_reset)
    assert_equal(
        _hex(after_reset),
        String("0cc175b9c0f1b6a831c399e269772661"),
        "a reset state absorbs a new message",
    )
    print("  test_streaming_contract: PASS")


def main() raises:
    test_rfc1321_suite()
    test_rfc1321_split_updates_equal_one_update()
    test_padding_boundary_split_updates_equal_one_update()
    test_one_million_a()
    test_long_input_irregular_chunks_and_fork()
    test_streaming_contract()
    print("test_md5_kat: ALL PASS")
