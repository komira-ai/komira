# =============================================================================
# test_link_create_only.mojo: link_create_only
# =============================================================================
#
# On scratch files under $TEST_TMPDIR (private to this run): a link over a
# name that exists answers EXISTS and leaves that name's file as it was; a
# new name answers LINKED and names the same file (one inode, two links); a
# missing source or a missing folder
# raises ENOENT by exact text and leaves no name behind.
# =============================================================================

from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.path_calls import LinkAnswer, link_create_only, lstat
from libc.posix import _read_env


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/link_" + tag
    mkdir(d)
    return d


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def test_link_over_a_name_answers_exists() raises:
    var d = _scratch("exists")
    _write(d + "/taken", "first")
    _write(d + "/other", "second")
    assert_true(
        link_create_only(d + "/other", d + "/taken") == LinkAnswer.EXISTS,
        "a link over an existing name answers EXISTS",
    )
    assert_equal(_read(d + "/taken"), "first", "the taken name is untouched")
    assert_equal(lstat(d + "/other").value().link_count, 1)
    assert_equal(lstat(d + "/taken").value().link_count, 1)
    # A file linked to its own name answers EXISTS too.
    assert_true(link_create_only(d + "/taken", d + "/taken") == LinkAnswer.EXISTS)


def test_a_new_name_answers_linked_and_shares_the_file() raises:
    var d = _scratch("linked")
    _write(d + "/blob.tmp", "cell bytes")
    assert_true(
        link_create_only(d + "/blob.tmp", d + "/blob") == LinkAnswer.LINKED
    )
    assert_equal(_read(d + "/blob"), "cell bytes")
    var a = lstat(d + "/blob.tmp").value()
    var b = lstat(d + "/blob").value()
    assert_equal(a.inode, b.inode, "both names name one file")
    assert_equal(a.link_count, 2)
    assert_equal(b.link_count, 2)


def test_a_missing_source_or_folder_raises_enoent() raises:
    var d = _scratch("missing")
    var source_error = String("no error")
    try:
        _ = link_create_only(d + "/absent", d + "/new")
    except e:
        source_error = String(e)
    assert_equal(
        source_error,
        "link_create_only('" + d + "/absent', '" + d
        + "/new'): ENOENT (errno 2)",
    )
    assert_false(Bool(lstat(d + "/new")), "no name is left behind")
    _write(d + "/present", "x")
    var folder_error = String("no error")
    try:
        _ = link_create_only(d + "/present", d + "/no_dir/new")
    except e:
        folder_error = String(e)
    assert_equal(
        folder_error,
        "link_create_only('" + d + "/present', '" + d
        + "/no_dir/new'): ENOENT (errno 2)",
    )


def test_answers_compare_by_value() raises:
    assert_true(LinkAnswer.LINKED != LinkAnswer.EXISTS)
    assert_true(LinkAnswer.EXISTS == LinkAnswer(True))


def main() raises:
    var suite = TestSuite()
    suite.test[test_link_over_a_name_answers_exists]()
    suite.test[test_a_new_name_answers_linked_and_shares_the_file]()
    suite.test[test_a_missing_source_or_folder_raises_enoent]()
    suite.test[test_answers_compare_by_value]()
    suite^.run()
