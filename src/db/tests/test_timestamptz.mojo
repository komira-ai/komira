# =============================================================================
# db/tests/test_timestamptz.mojo
# The TIMESTAMPTZ field type (timestamptz.mojo): microseconds since the UNIX
# epoch, carried unchanged through every constructor, compared by that count,
# and written as the bare count. The epoch, a negative instant before it and
# the Int64 ends are the boundaries.
# =============================================================================
# Every expected value is written out by hand, never computed by the code
# under test.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from db.timestamptz import Timestamptz


def test_default_is_the_epoch() raises:
    var t = Timestamptz()
    assert_equal(t.unix_micros(), Int64(0))
    assert_equal(String(t), "0")


def test_constructors_keep_the_count() raises:
    # 2026-09-01T00:00:00Z is 1788220800 s after the epoch.
    var micros = Int64(1788220800000000)
    assert_equal(Timestamptz(micros).unix_micros(), micros)
    assert_equal(Timestamptz.from_micros(micros).unix_micros(), micros)
    assert_true(Timestamptz(micros) == Timestamptz.from_micros(micros))


def test_order_and_equality() raises:
    var before = Timestamptz(Int64(-1))
    var epoch = Timestamptz()
    var after = Timestamptz(Int64(1))
    assert_true(before < epoch)
    assert_false(epoch < before)
    assert_false(epoch < epoch)
    assert_true(before <= epoch)
    assert_true(epoch <= epoch)
    assert_false(after <= epoch)
    assert_true(before != after)
    assert_false(epoch != Timestamptz(Int64(0)))
    assert_true(epoch == Timestamptz(Int64(0)))


def test_written_as_the_bare_count() raises:
    assert_equal(String(Timestamptz(Int64(-1))), "-1")
    assert_equal(String(Timestamptz(Int64.MAX)), "9223372036854775807")
    var written = String()
    Timestamptz(Int64.MIN).write_to(written)
    assert_equal(written, "-9223372036854775808")


def main() raises:
    print("== db Timestamptz ==")
    test_default_is_the_epoch()
    test_constructors_keep_the_count()
    test_order_and_equality()
    test_written_as_the_bare_count()
    print("PASS test_timestamptz")
