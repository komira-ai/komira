# =============================================================================
# test_flock.mojo: flock_try and flock_unlock
# =============================================================================
#
# Two `open`s of one scratch file are two holders, even in one process. A
# second exclusive lock answers HELD and is not an error; shared locks
# share; unlocking or closing the holder frees the lock; asking again on
# the holder changes its mode; a descriptor that is not open raises EBADF,
# by exact text.
# =============================================================================

from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_true

from libc.fd_calls import FlockAnswer, FlockMode, flock_try, flock_unlock
from libc.posix import _read_env
from libc.posix_io import RawWriteFd


def _scratch_file(tag: String) raises -> String:
    """A new empty file in a new directory under $TEST_TMPDIR, which the
    runner makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/flock_" + tag
    mkdir(d)
    var path = d + "/node.lock"
    var fd = RawWriteFd.open_truncate(path)
    fd.close()
    return path


def test_second_flock_answers_held() raises:
    var path = _scratch_file("held")
    var first = RawWriteFd.open_existing_append(path)
    var second = RawWriteFd.open_existing_append(path)
    assert_true(flock_try(first.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
    assert_true(
        flock_try(second.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.HELD,
        "a second exclusive lock answers HELD",
    )
    assert_true(
        flock_try(second.raw(), FlockMode.SHARED) == FlockAnswer.HELD,
        "a shared lock beside an exclusive one answers HELD",
    )
    # The holder asking again keeps its lock.
    assert_true(flock_try(first.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
    first.close()
    second.close()


def test_unlock_frees_the_lock() raises:
    var path = _scratch_file("unlock")
    var first = RawWriteFd.open_existing_append(path)
    var second = RawWriteFd.open_existing_append(path)
    assert_true(flock_try(first.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
    flock_unlock(first.raw())
    assert_true(
        flock_try(second.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN,
        "after unlock another holder takes it",
    )
    # Unlocking a descriptor that holds nothing is not an error.
    flock_unlock(first.raw())
    first.close()
    second.close()


def test_closing_the_holder_frees_the_lock() raises:
    var path = _scratch_file("close")
    var first = RawWriteFd.open_existing_append(path)
    var second = RawWriteFd.open_existing_append(path)
    assert_true(flock_try(first.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
    first.close()
    assert_true(flock_try(second.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
    second.close()


def test_shared_locks_share_and_exclude_exclusive() raises:
    var path = _scratch_file("shared")
    var a = RawWriteFd.open_existing_append(path)
    var b = RawWriteFd.open_existing_append(path)
    var c = RawWriteFd.open_existing_append(path)
    assert_true(flock_try(a.raw(), FlockMode.SHARED) == FlockAnswer.TAKEN)
    assert_true(
        flock_try(b.raw(), FlockMode.SHARED) == FlockAnswer.TAKEN,
        "two shared locks share",
    )
    assert_true(
        flock_try(c.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.HELD,
        "an exclusive lock beside shared ones answers HELD",
    )
    # `a` cannot become exclusive while `b` shares; once `b` lets go it can.
    assert_true(flock_try(a.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.HELD)
    flock_unlock(b.raw())
    assert_true(flock_try(a.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
    assert_true(flock_try(b.raw(), FlockMode.SHARED) == FlockAnswer.HELD)
    a.close()
    b.close()
    c.close()


def test_a_closed_descriptor_answers_ebadf() raises:
    var lock_error = String("no error")
    try:
        _ = flock_try(Int32(-1), FlockMode.EXCLUSIVE)
    except e:
        lock_error = String(e)
    assert_equal(lock_error, "flock_try(fd -1, exclusive): EBADF (errno 9)")
    var shared_error = String("no error")
    try:
        _ = flock_try(Int32(-1), FlockMode.SHARED)
    except e:
        shared_error = String(e)
    assert_equal(shared_error, "flock_try(fd -1, shared): EBADF (errno 9)")
    var unlock_error = String("no error")
    try:
        flock_unlock(Int32(-1))
    except e:
        unlock_error = String(e)
    assert_equal(unlock_error, "flock_unlock(fd -1): EBADF (errno 9)")


def test_answers_and_modes_compare_by_value() raises:
    assert_true(FlockAnswer.TAKEN != FlockAnswer.HELD)
    assert_true(FlockMode.SHARED != FlockMode.EXCLUSIVE)
    assert_true(FlockMode.SHARED == FlockMode(False))


def main() raises:
    var suite = TestSuite()
    suite.test[test_second_flock_answers_held]()
    suite.test[test_unlock_frees_the_lock]()
    suite.test[test_closing_the_holder_frees_the_lock]()
    suite.test[test_shared_locks_share_and_exclude_exclusive]()
    suite.test[test_a_closed_descriptor_answers_ebadf]()
    suite.test[test_answers_and_modes_compare_by_value]()
    suite^.run()
