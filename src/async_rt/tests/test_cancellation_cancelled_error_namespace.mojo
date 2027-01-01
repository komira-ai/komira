# =============================================================================
# test_cancellation_cancelled_error_namespace.mojo
# =============================================================================
# The CancelledError reached through async_rt.cancellation.cancelled_error is
# the same type as the one in async_rt.errors.io_error: it carries the op_id
# and the reason it was built with, and a copy is independent of the source.
# =============================================================================

from std.testing import TestSuite, assert_equal

from async_rt.cancellation.cancelled_error import CancelledError
from async_rt.errors.io_error import CancelledError as ErrorsCancelledError


def test_fields_round_trip() raises:
    var e = CancelledError(op_id=Int64(42), reason=String("deadline"))
    assert_equal(Int(e.op_id), 42)
    assert_equal(e.reason, String("deadline"))


def test_negative_op_id_and_empty_reason_are_kept() raises:
    var e = CancelledError(op_id=Int64(-1), reason=String(""))
    assert_equal(Int(e.op_id), -1)
    assert_equal(e.reason, String(""))


def test_namespace_alias_is_the_errors_type() raises:
    # Passing the cancellation-namespace value to a function typed with the
    # errors-module name only compiles when both names are one type.
    var e = CancelledError(op_id=Int64(5), reason=String("same"))
    var f: ErrorsCancelledError = e.copy()
    assert_equal(Int(f.op_id), 5)
    assert_equal(f.reason, String("same"))


def test_copy_is_independent_of_source() raises:
    var a = CancelledError(op_id=Int64(1), reason=String("one"))
    var b = a.copy()
    b.reason = String("changed")
    b.op_id = Int64(2)
    assert_equal(a.reason, String("one"))
    assert_equal(Int(a.op_id), 1)
    assert_equal(b.reason, String("changed"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
