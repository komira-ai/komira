# =============================================================================
# tests/test_in_memory.mojo
#   The suite on the in-memory store, and on the fault and gate wrappers
#   over it with nothing planned.
# =============================================================================
#
# `SharedInMemoryConditionalStore` refuses a create of the bytes a key
# already holds, so it runs with `IdenticalPut.refused()`. The wrappers pass
# every call through when nothing is planned or armed, so they conform as
# the store they wrap does.
# =============================================================================

from std.testing import assert_equal, assert_true

from objectstore.fault_store import FaultStore
from objectstore.gate_store import GateStore
from objectstore.path import Path
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore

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


def test_the_in_memory_store_passes_every_case() raises:
    """Every case passes, in the suite's order, and the run leaves nothing
    under its root."""
    var store = SharedInMemoryConditionalStore()
    var report = run_suite(store, String("conformance/"), IdenticalPut.refused())
    assert_equal(String(report), String(ALL_PASS))
    assert_true(report.passed())
    var left = store.list_page(Path.parse("conformance/"), None, 1000)
    assert_equal(len(left.objects), 0, "the run removed what it wrote")


def test_a_second_run_on_the_same_root_passes() raises:
    """The clean-up of one run leaves the root as the next run needs it."""
    var store = SharedInMemoryConditionalStore()
    _ = run_suite(store, String("again/"), IdenticalPut.refused())
    var report = run_suite(store, String("again/"), IdenticalPut.refused())
    assert_equal(String(report), String(ALL_PASS))


def test_the_fault_wrapper_with_nothing_planned_passes() raises:
    """FaultStore passes every call through when no fault is planned."""
    var store = FaultStore(SharedInMemoryConditionalStore())
    var report = run_suite(store, String("fault/"), IdenticalPut.refused())
    assert_equal(String(report), String(ALL_PASS))


def test_the_gate_wrapper_with_no_gate_armed_passes() raises:
    """GateStore passes every call through when no gate is armed."""
    var store = GateStore(SharedInMemoryConditionalStore())
    var report = run_suite(store, String("gate/"), IdenticalPut.refused())
    assert_equal(String(report), String(ALL_PASS))


def test_declaring_identical_writes_accepted_fails_the_store() raises:
    """The in-memory store refuses an identical create, so a run that says
    the store accepts one fails the identical-put and create-race cases and
    passes the rest: the declaration is checked, not trusted."""
    var store = SharedInMemoryConditionalStore()
    var report = run_suite(store, String("declared/"), IdenticalPut.accepted())
    assert_true(not report.passed())
    var failed = report.failed_cases()
    assert_equal(len(failed), 2)
    assert_equal(failed[0], String("identical-put"))
    assert_equal(failed[1], String("create-race"))


def main() raises:
    test_the_in_memory_store_passes_every_case()
    test_a_second_run_on_the_same_root_passes()
    test_the_fault_wrapper_with_nothing_planned_passes()
    test_the_gate_wrapper_with_no_gate_armed_passes()
    test_declaring_identical_writes_accepted_fails_the_store()
    print("[test_in_memory] PASS")
