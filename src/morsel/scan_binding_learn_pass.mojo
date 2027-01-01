# =============================================================================
# scan_binding_learn_pass -- learn the columns of an open-kind scan at bind
# =============================================================================
#
# A client that authors a plan over a database table does not know the table's
# columns: it writes the scan's binding with no schema (zero fields) and the
# kind's `build_binding` reads them. `learn_binding_columns` is that step. For
# a PLAN_SCAN whose binding is an open kind (binding-backed, no legacy source
# type) that `resolvers` serves and whose schema has no columns, it replaces
# the binding with the one `learn_binding` returns for the binding's own
# params and credential name (on the reactor the caller passes), and the leaf's output schema with the learned
# schema (the leaf's
# projection and filter stay). A PLAN_LIMIT above the leaf restates its output
# schema from its child.
#
# The walk goes down the root chain of PLAN_LIMIT nodes to the PLAN_SCAN only.
# A leaf anywhere else is left as it is.
#
# `plan_has_served_open_leaf` says whether a plan holds an open-kind leaf that
# `resolvers` serves, so a caller runs the execution-time pass
# (`scan_binding_resolve_pass`) only for a plan that needs it.

from arrow.schema import SchemaBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from plan_expr.expr import Expr
from plan_ir.logical_plan import (
    LogicalPlan,
    PLAN_AGGREGATE,
    PLAN_ASOF_JOIN,
    PLAN_CAST_TO_VARCHAR,
    PLAN_DISTINCT,
    PLAN_EXCHANGE,
    PLAN_FILTER,
    PLAN_JOIN,
    PLAN_LIMIT,
    PLAN_MAP_BATCHES,
    PLAN_PARTITION_BY,
    PLAN_PARTITION_TOPN,
    PLAN_PROJECT,
    PLAN_SCAN,
    PLAN_SORT,
    PLAN_TOPN,
    PLAN_UNION,
    PLAN_UNNEST,
)
from scan_source.scan_binding import SCAN_LEGACY_SOURCE_TYPE_NONE
from scan_source.source_variant import SourceVariant
from morsel.scan_morsel_resolver import ScanMorselResolvers


def _is_open_leaf(plan: LogicalPlan) -> Bool:
    """True iff `plan`, a PLAN_SCAN (both callers check the tag), is over an
    open kind: binding-backed with no legacy source type. A scan with no
    payload is not one."""
    if not plan._scan or not plan._scan.value()[].source.is_binding_backed():
        return False
    return (
        plan._scan.value()[].source.binding_ref().legacy_source_type
        == SCAN_LEGACY_SOURCE_TYPE_NONE
    )


def _is_served_open_leaf(
    plan: LogicalPlan, resolvers: ScanMorselResolvers
) -> Bool:
    return _is_open_leaf(plan) and resolvers.contains(
        plan._scan.value()[].source.binding_ref().kind_id
    )


def _learn_leaf(
    mut plan: LogicalPlan,
    resolvers: ScanMorselResolvers,
    mut reactor: Reactor[NoopSink],
) raises -> Int:
    """Learn one leaf. 1 when it was replaced, 0 when it is left alone."""
    if not _is_served_open_leaf(plan, resolvers):
        return 0
    ref sd = plan._scan.value()[]
    ref cached = sd.source.binding_ref()
    if cached.schema.num_columns() > 0:
        return 0
    ref r = resolvers.get(cached.kind_id)
    var learned = r.learn_binding(cached.params, cached.credential, reactor)
    var schema = learned.schema.copy()
    var projection: Optional[List[String]] = None
    if sd.projection:
        projection = Optional(sd.projection.value().copy())
    var filter: Optional[Expr] = None
    if sd.filter:
        filter = Optional(sd.filter.value().copy())
    var boundedness = sd.boundedness
    plan = LogicalPlan.scan_from_source(
        SourceVariant.from_binding(learned^),
        schema^,
        projection^,
        filter^,
        boundedness=boundedness,
    )
    return 1


def learn_binding_columns(
    mut plan: LogicalPlan,
    resolvers: ScanMorselResolvers,
    mut reactor: Reactor[NoopSink],
) raises -> Int:
    """Learn the columns of the open-kind scan at the end of `plan`'s root
    chain of PLAN_LIMIT nodes (or of `plan` itself, a PLAN_SCAN), driving the
    kind's I/O on the caller's `reactor`. Returns the number of leaves
    replaced, 0 or 1. See the file header.

    Raises:
        Whatever the kind's `build_binding` raises, unchanged.
    """
    if plan.tag == PLAN_SCAN:
        return _learn_leaf(plan, resolvers, reactor)
    if plan.tag != PLAN_LIMIT or not plan._limit:
        return 0
    var n = learn_binding_columns(
        plan._limit.value()[].child[], resolvers, reactor
    )
    if n > 0:
        var builder = SchemaBuilder()
        ref child_schema = plan._limit.value()[].child[].output_schema
        for i in range(child_schema.num_columns()):
            builder.add_field(child_schema.field_at_unchecked(i))
        plan.output_schema = builder.build()
    return n


def plan_has_served_open_leaf(
    plan: LogicalPlan, resolvers: ScanMorselResolvers
) -> Bool:
    """True iff `plan` holds a scan leaf over an open kind that `resolvers`
    serves, reached through plan children (an expression's subquery is not
    descended)."""
    var tag = plan.tag
    if tag == PLAN_SCAN:
        return _is_served_open_leaf(plan, resolvers)
    if tag == PLAN_FILTER and plan._filter:
        return plan_has_served_open_leaf(
            plan._filter.value()[].child[], resolvers
        )
    if tag == PLAN_PROJECT and plan._project:
        return plan_has_served_open_leaf(
            plan._project.value()[].child[], resolvers
        )
    if tag == PLAN_AGGREGATE and plan._aggregate:
        return plan_has_served_open_leaf(
            plan._aggregate.value()[].child[], resolvers
        )
    if tag == PLAN_SORT and plan._sort:
        return plan_has_served_open_leaf(
            plan._sort.value()[].child[], resolvers
        )
    if tag == PLAN_LIMIT and plan._limit:
        return plan_has_served_open_leaf(
            plan._limit.value()[].child[], resolvers
        )
    if tag == PLAN_DISTINCT and plan._distinct:
        return plan_has_served_open_leaf(
            plan._distinct.value()[].child[], resolvers
        )
    if tag == PLAN_TOPN and plan._topn:
        return plan_has_served_open_leaf(
            plan._topn.value()[].child[], resolvers
        )
    if tag == PLAN_PARTITION_BY and plan._partition_by:
        return plan_has_served_open_leaf(
            plan._partition_by.value()[].child[], resolvers
        )
    if tag == PLAN_PARTITION_TOPN and plan._partition_topn:
        return plan_has_served_open_leaf(
            plan._partition_topn.value()[].child[], resolvers
        )
    if tag == PLAN_CAST_TO_VARCHAR and plan._cast_to_varchar:
        return plan_has_served_open_leaf(
            plan._cast_to_varchar.value()[].child[], resolvers
        )
    if tag == PLAN_EXCHANGE and plan._exchange:
        return plan_has_served_open_leaf(
            plan._exchange.value()[].child[], resolvers
        )
    if tag == PLAN_MAP_BATCHES and plan._map_batches:
        return plan_has_served_open_leaf(
            plan._map_batches.value()[].child[], resolvers
        )
    if tag == PLAN_UNNEST and plan._unnest:
        return plan_has_served_open_leaf(
            plan._unnest.value()[].child[], resolvers
        )
    if tag == PLAN_JOIN and plan._join:
        ref j = plan._join.value()[]
        return plan_has_served_open_leaf(
            j.left[], resolvers
        ) or plan_has_served_open_leaf(j.right[], resolvers)
    if tag == PLAN_ASOF_JOIN and plan._asof_join:
        ref aj = plan._asof_join.value()[]
        return plan_has_served_open_leaf(
            aj.left[], resolvers
        ) or plan_has_served_open_leaf(aj.right[], resolvers)
    if tag == PLAN_UNION and plan._union:
        ref u = plan._union.value()[]
        for i in range(u.num_children()):
            if plan_has_served_open_leaf(u.children[i][], resolvers):
                return True
        return False
    return False
