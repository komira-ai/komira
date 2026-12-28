# =============================================================================
# hashing/tests/test_crc32c.mojo -- known-answer vectors for CRC-32C.
# =============================================================================
#
# CRC-32C is the Castagnoli CRC: reflected polynomial 0x82F63B78, initial value
# 0xFFFFFFFF, final XOR 0xFFFFFFFF. The expected values are its published check
# value ("123456789" -> 0xE3069283) and the four 32-byte vectors of RFC 3720,
# appendix B.4, each cross-checked against an independent bitwise
# implementation. Each test holds one property:
#
#   test_check_value                the catalogue check value of "123456789"
#   test_rfc3720_vectors            32 bytes of 0x00, of 0xFF, ascending and
#                                   descending
#   test_empty_input                no bytes is 0; appending no bytes keeps
#                                   the CRC it was given
#   test_every_single_byte          each of the 256 one-byte inputs equals a
#                                   bitwise CRC computed here, one bit at a time
#   test_append_equals_whole        crc32c_append(crc32c(a), b) == crc32c(a + b)
#                                   at every split of two inputs
#   test_append_in_many_pieces      a CRC carried over 1-byte, 7-byte and
#                                   uneven pieces equals the CRC of the whole
# =============================================================================

from std.testing import assert_equal, assert_not_equal

from hashing import crc32c, crc32c_append


def _bitwise_crc32c(data: Span[UInt8, _]) -> UInt32:
    """The CRC-32C of `data`, one bit at a time, with no table: the oracle the
    table-driven `crc32c` is held to."""
    var crc = UInt32(0xFFFFFFFF)
    for i in range(len(data)):
        crc ^= UInt32(data[i])
        for _ in range(8):
            var low = crc & UInt32(1)
            crc = (crc >> UInt32(1)) ^ (UInt32(0x82F63B78) * low)
    return crc ^ UInt32(0xFFFFFFFF)


def _filled(n: Int, value: UInt8) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for _ in range(n):
        out.append(value)
    return out^


def _counting(start: Int, n: Int, step: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((start + step * i) & 0xFF))
    return out^


def test_check_value() raises:
    assert_equal(crc32c("123456789".as_bytes()), UInt32(0xE3069283))
    # Not the IEEE CRC-32 of the same bytes (0xCBF43926): the polynomial is
    # Castagnoli's.
    assert_not_equal(crc32c("123456789".as_bytes()), UInt32(0xCBF43926))


def test_rfc3720_vectors() raises:
    var zeros = _filled(32, 0x00)
    assert_equal(crc32c(Span(zeros)), UInt32(0x8A9136AA))
    var ones = _filled(32, 0xFF)
    assert_equal(crc32c(Span(ones)), UInt32(0x62A8AB43))
    var ascending = _counting(0, 32, 1)
    assert_equal(crc32c(Span(ascending)), UInt32(0x46DD794E))
    var descending = _counting(31, 32, -1)
    assert_equal(crc32c(Span(descending)), UInt32(0x113FDB5C))


def test_empty_input() raises:
    var none = List[UInt8]()
    assert_equal(crc32c(Span(none)), UInt32(0))
    assert_equal(crc32c_append(UInt32(0), Span(none)), UInt32(0))
    assert_equal(
        crc32c_append(UInt32(0xE3069283), Span(none)), UInt32(0xE3069283)
    )
    assert_equal(
        crc32c_append(UInt32(0xFFFFFFFF), Span(none)), UInt32(0xFFFFFFFF)
    )


def test_every_single_byte() raises:
    # Each one-byte input reads a different entry of the table, so this checks
    # all 256 entries. 0x00 and 0x80 are also spelled out: a zero byte is
    # input, and a byte >= 0x80 is widened without sign extension.
    var one = List[UInt8]()
    one.append(UInt8(0))
    for b in range(256):
        one[0] = UInt8(b)
        assert_equal(crc32c(Span(one)), _bitwise_crc32c(Span(one)))
    one[0] = UInt8(0x00)
    assert_equal(crc32c(Span(one)), UInt32(0x527D5351))
    one[0] = UInt8(0x80)
    assert_equal(crc32c(Span(one)), UInt32(0xD08B6829))
    assert_equal(crc32c("a".as_bytes()), UInt32(0xC1D04330))


def test_append_equals_whole() raises:
    var digits = "123456789".as_bytes()
    for cut in range(len(digits) + 1):
        var head = crc32c(digits[:cut])
        assert_equal(crc32c_append(head, digits[cut:]), UInt32(0xE3069283))

    var all_bytes = _counting(0, 256, 1)
    var whole = Span(all_bytes)
    assert_equal(crc32c(whole), UInt32(0x9C44184B))
    assert_equal(crc32c(whole), _bitwise_crc32c(whole))
    for cut in range(len(all_bytes) + 1):
        var head = crc32c(whole[:cut])
        assert_equal(crc32c_append(head, whole[cut:]), UInt32(0x9C44184B))


def test_append_in_many_pieces() raises:
    var all_bytes = _counting(0, 256, 1)
    var whole = Span(all_bytes)
    for piece in [1, 7, 100, 255, 256, 300]:
        var crc = UInt32(0)
        var at = 0
        while at < len(all_bytes):
            var end = min(at + piece, len(all_bytes))
            crc = crc32c_append(crc, whole[at:end])
            at = end
        assert_equal(crc, UInt32(0x9C44184B))


def main() raises:
    test_check_value()
    test_rfc3720_vectors()
    test_empty_input()
    test_every_single_byte()
    test_append_equals_whole()
    test_append_in_many_pieces()
    print("all CRC-32C tests passed")
