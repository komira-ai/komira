# =============================================================================
# tests/test_local_fs.mojo
#   The suite on the local store, under the test's scratch directory.
# =============================================================================
#
# `LocalFsConditionalStore` keeps each object in a file of its own under a
# root folder and creates through link(2), so a create on a used key is
# refused whatever the bytes: it runs with `IdenticalPut.refused()`. Its
# clones share the folder, so the race case's writers, each on a thread of
# its own, write to one store.
# =============================================================================

from std.testing import assert_equal, assert_true

from objectstore.local_fs_conditional_store import LocalFsConditionalStore
from objectstore.path import Path
from runtime_paths import test_tmpdir

from komira_objectstore_conformance import IdenticalPut, run_suite


comptime ALL_PASS = (
    "PASS claims\n"
    + "PASS create-only\n"
    + "PASS identical-put\n"
    + "PASS create-race\n"
    + "PASS streamed\n"
    + "PASS range\n"
    + "PASS head\n"
    + "PASS delete\n"
    + "PASS list\n"
    + "PASS pages\n"
)


def test_the_local_store_passes_every_case() raises:
    """Every case passes, in the suite's order, and the run leaves nothing
    under its root."""
    var store = LocalFsConditionalStore(test_tmpdir() + "/objectstore_conformance_local")
    var report = run_suite(store, String("conformance/"), IdenticalPut.refused())
    assert_equal(String(report), String(ALL_PASS))
    assert_true(report.passed())
    var left = store.list_page(Path.parse("conformance/"), None, 1000)
    assert_equal(len(left.objects), 0, "the run removed what it wrote")


def test_a_reopened_store_passes_again() raises:
    """A second store over the same folder (as after a restart) passes on
    the root the first run used and cleaned."""
    var root = test_tmpdir() + "/objectstore_conformance_reopened"
    var first = LocalFsConditionalStore(root)
    assert_equal(
        String(run_suite(first, String("r/"), IdenticalPut.refused())), String(ALL_PASS)
    )
    var second = LocalFsConditionalStore(root)
    assert_equal(
        String(run_suite(second, String("r/"), IdenticalPut.refused())), String(ALL_PASS)
    )


def main() raises:
    test_the_local_store_passes_every_case()
    test_a_reopened_store_passes_again()
    print("[test_local_fs] PASS")
