# =============================================================================
# db/tests/test_db_uuid.mojo
# The DB `Uuid` (db_uuid.mojo) over the core one: the nil value, a
# round trip through the 16-byte constructor (the generated `from_row` path)
# and back through `bytes()` / `as_bytes()` (the generated `to_row` path),
# the hyphenated text both ways, ordering and equality, the wrapped core
# value, a minted UUIDv7's version and variant bits, and the parse refusals.
# =============================================================================
# Every expected value is written out by hand from RFC 9562's layout and the
# docstrings of db_uuid.mojo, never computed by the code under test.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_raises, assert_true

from db.db_uuid import Uuid, from_hyphenated, generate_uuidv7
from uuid.uuid import Uuid as CoreUuid


comptime _TEXT = "0189a2b3-c4d5-7e6f-8a9b-0c1d2e3f4a5b"


def _bytes() -> Array[UInt8, 16]:
    var b = Array[UInt8, 16](fill=0)
    b[0] = 0x01
    b[1] = 0x89
    b[2] = 0xA2
    b[3] = 0xB3
    b[4] = 0xC4
    b[5] = 0xD5
    b[6] = 0x7E
    b[7] = 0x6F
    b[8] = 0x8A
    b[9] = 0x9B
    b[10] = 0x0C
    b[11] = 0x1D
    b[12] = 0x2E
    b[13] = 0x3F
    b[14] = 0x4A
    b[15] = 0x5B
    return b^


def test_nil_is_sixteen_zero_bytes() raises:
    var nil = Uuid()
    for i in range(16):
        assert_equal(Int(nil.byte_at(i)), 0)
    assert_equal(nil.to_hyphenated(), "00000000-0000-0000-0000-000000000000")


def test_bytes_round_trip_and_text() raises:
    var u = Uuid(_bytes())
    var want = _bytes()
    var got = u.bytes()
    var alias_got = u.as_bytes()
    for i in range(16):
        assert_equal(Int(got[i]), Int(want[i]))
        assert_equal(Int(alias_got[i]), Int(want[i]))
        assert_equal(Int(u.byte_at(i)), Int(want[i]))
    assert_equal(u.to_hyphenated(), _TEXT)
    assert_equal(String(u), _TEXT)
    var written = String()
    u.write_to(written)
    assert_equal(written, _TEXT)


def test_parse_accepts_upper_case_and_equals_bytes() raises:
    var parsed = from_hyphenated("0189A2B3-C4D5-7E6F-8A9B-0C1D2E3F4A5B")
    assert_true(parsed == Uuid(_bytes()))
    assert_false(parsed != Uuid(_bytes()))


def test_order_and_inequality() raises:
    var low = Uuid(_bytes())
    var high_bytes = _bytes()
    high_bytes[15] = 0x5C
    var high = Uuid(high_bytes)
    assert_true(low < high)
    assert_false(high < low)
    assert_false(low < low)
    assert_true(low != high)
    assert_false(low == high)


def test_core_wraps_the_same_value() raises:
    var core = CoreUuid(_bytes())
    var u = Uuid(core)
    assert_true(u.core() == core)
    assert_equal(u.to_hyphenated(), _TEXT)


def test_minted_v7_has_version_and_variant() raises:
    var u = generate_uuidv7()
    # Version 7 in the high nibble of byte 6; variant 0b10 in the top bits of
    # byte 8 (RFC 9562, section 5.7).
    assert_equal(Int(u.byte_at(6) >> 4), 7)
    assert_equal(Int(u.byte_at(8) >> 6), 2)


def test_parse_refusals() raises:
    with assert_raises(contains="Uuid.from_hyphenated: did not yield 16 bytes"):
        _ = from_hyphenated("0189a2b3-c4d5-7e6f-8a9b")
    with assert_raises(contains="Uuid.from_hyphenated: truncated UUID hex"):
        _ = from_hyphenated("0189a2b3c4d57e6f8a9b0c1d2e3f4a5")


def main() raises:
    print("== db Uuid over the core Uuid ==")
    test_nil_is_sixteen_zero_bytes()
    test_bytes_round_trip_and_text()
    test_parse_accepts_upper_case_and_equals_bytes()
    test_order_and_inequality()
    test_core_wraps_the_same_value()
    test_minted_v7_has_version_and_variant()
    test_parse_refusals()
    print("PASS test_db_uuid")
