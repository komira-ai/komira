"""The resolve pass leaves a `komira.generate_series` leaf to lowering
(`morsel/scan_binding_resolve_pass.mojo`).

A series binding (a `generate_series` / `range` in FROM, and the one row of a
FROM-less SELECT) is an open-kind binding no resolver serves: lowering serves
it from the parameters it carries. Plan-level only; nothing is executed.

What each test proves:
  * test_a_series_leaf_is_left_to_lowering: with no kind registered, the walk
    over a series scan, and over a filter above one, resolves no leaf, raises
    nothing, records no snapshot and leaves the leaf the same series binding.
    Catches the walk treating a series leaf as an open kind it must resolve,
    which raises SCAN_KIND_NOT_EXECUTABLE for any plan holding a FROM-less
    SELECT beside a scan of a registered kind.
"""

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan, PLAN_FILTER, PLAN_SCAN
from scan_source.scan_registry import ScanRegistry
from scan_source.series_scan import (
    SeriesSpec,
    is_series_binding,
    series_scan_binding,
    series_spec_of,
)
from scan_source.source_variant import SourceVariant
from morsel.scan_binding_resolve_pass import (
    ResolvedScanSnapshot,
    resolve_plan_binding_leaves,
)
from morsel.scan_morsel_resolver import ScanMorselResolvers


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _one_row() raises -> LogicalPlan:
    """The scan of `range(0, 1)` as the column `x`: one row, 0."""
    var spec = SeriesSpec(String("x"), False, 0, 1, 1, 0, False)
    var schema = spec.schema()
    var src = SourceVariant.from_binding(series_scan_binding(spec, String("range")))
    return LogicalPlan.scan_from_source(src^, schema^, row_count=Optional[Int](1))


def _assert_series_leaf(plan: LogicalPlan) raises:
    assert_equal(plan.tag, PLAN_SCAN)
    ref sd = plan.scan_data_ref()
    assert_true(is_series_binding(sd.source), "the leaf is still a series")
    var spec = series_spec_of(sd.source.binding_ref())
    assert_equal(spec.column, String("x"))
    assert_equal(spec.stop, Int64(1))


def test_a_series_leaf_is_left_to_lowering() raises:
    var resolvers = ScanMorselResolvers()
    var registry = ScanRegistry()
    var snaps = List[ResolvedScanSnapshot]()
    var reactor = _reactor()
    var leaf = _one_row()
    assert_equal(
        resolve_plan_binding_leaves(leaf, resolvers, reactor, registry, snaps),
        0,
    )
    _assert_series_leaf(leaf)
    var pred = Expr.literal(ScalarValue.from_bool(True))
    var filtered = LogicalPlan.filter(pred^, _one_row())
    assert_equal(
        resolve_plan_binding_leaves(
            filtered, resolvers, reactor, registry, snaps
        ),
        0,
    )
    assert_equal(filtered.tag, PLAN_FILTER)
    _assert_series_leaf(filtered.filter_data_ref().child[])
    assert_equal(len(snaps), 0)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_series_leaf_is_left_to_lowering]()
    suite^.run()
