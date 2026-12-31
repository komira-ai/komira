# optimizer

Logical-plan rewrite rules, the driver that runs them over one plan in a
fixed order (`optimizer_driver`), plus the cardinality and cost estimates the
join-reorder and aggregate rules read. Each rule takes a `LogicalPlan` and
returns the rewritten plan (most also have an `_inplace` form;
`plan_scan_shares` returns a `ScanSharePlan` descriptor instead); nothing
here executes a plan.

| module | what it holds |
|---|---|
| `optimizer_filter` | filter fusion, filter decomposition, predicate pushdown, cross-join elimination and equi-filter folding (not over a cross join whose right side is always one row, a decorrelated scalar, whose equality stays a filter), join residual to side |
| `optimizer_udf_opacity` | whether a Filter may move below a UDF-carrying Project: the columns a typed UDF writes (`udf_modified_columns`), whether it is opaque to pushdown, whether it passes a column through, and the plan-level check `push_predicates_down` calls (`udf_project_passes_predicate`) |
| `optimizer_filter_selectivity` | predicate-aware filter selectivity estimates and the scaling of table stats by a selectivity |
| `optimizer_or_factoring` | hoisting conjuncts common to every branch of an OR above the OR |
| `optimizer_symmetric_or` | inferring single-column IN predicates from a symmetric swap OR (`(A=x AND B=y) OR (A=y AND B=x)`) |
| `optimizer_project_merge_guard` | substituting an outer expression through an inner Project, and whether that is safe; the predicate that means the same below a Project |
| `optimizer_projection` | projection pushdown to scans and column pruning, project merge, identity-project elimination, late materialization of a Filter's scan |
| `optimizer_materialize_agg_input` | lifting computed aggregate inputs into a Project spliced under the Aggregate |
| `optimizer_join` | inner-to-semi conversion, join build-side selection, the SEMI/ANTI reducer pushdown (`OptimizerConfig.semi_pushdown`), the join-reorder output-order guard and absorbing a projection into an aggregate |
| `optimizer_misc` | limit pushdown, sort + limit fusion into TopN, TopN below a Project, row-count estimate |
| `topn_tiebreak_policy` | the deterministic TopN tie-break list as the optimizer reads it |
| `optimizer_expr` | constant folding, predicate simplification, common subexpression elimination, OR-of-equalities to IN-list rewrite |
| `view_resolution_pass` | inlining registered views in place of view-reference leaves (depth limit, cycle detection) |
| `partition_prune_scans` | Hive-partition pruning of a partitioned scan's path list from Filter conjuncts on partition columns |
| `attach_hive_predicate` | attaching the partition predicate of a Filter (or an empty one) to a lazy dir-scanning Hive scan, leaving the data residual on the Filter |
| `flatten_dependent_joins` | lowering correlated subquery expressions into joins: EXISTS / NOT EXISTS / IN as a bare filter conjunct into SEMI / ANTI joins, a scalar subquery anywhere in a filter predicate or a projection into a LEFT join on its correlation keys whose value replaces it (the SQL binder's grouped body, whose value is also its value over no row) |
| `flatten_scalar` | the scalar subqueries inside an expression, for `flatten_dependent_joins`: replacing each with its value over the LEFT join it adds, and finding an EXISTS / NOT EXISTS / IN that sits inside a larger expression, which is refused |
| `flatten_hoist` | the outer-reference hoist of `flatten_dependent_joins`: splitting a correlated subquery's inner Filter into join keys, join residual and inner-only conjuncts, and refusing a conjunct it cannot place |
| `join_predicate_decompose` | splitting a raw join predicate into equi keys and a residual |
| `scalar_subquery_decorrelate` | lowering an uncorrelated scalar subquery with a provably single-row inner plan into a broadcast cross join, in a filter or a projection, under a CASE too; a body that may be empty (a LIMIT) is joined through a global `max`, so the cross join sees one row (NULL when the body has none), and only for a column type that `max` carries; a scalar inside a body is decorrelated in that body |
| `resolve_scalar_subqueries` | finding uncorrelated scalar subqueries and inlining bound values as literals |
| `optimizer_resolve_scalar_subqueries` | the driver for that pass: fold on a binding, record a request on a miss |
| `optimizer_scalar_broadcast` | rewriting a Filter comparing against an aggregate of its own grouped input with a bound scalar value |
| `optimizer_scalar_deps` | `ScalarDepTable`: the bindings and requests through which the engine supplies sub-plan results the optimizer does not execute |
| `optimizer_shared_relation_cse` | detecting a base relation shared by both sides of a decorrelated scalar-subquery cross join, and installing it once for both consumers |
| `optimizer_result` | `OptimizeResult` and the status codes of the non-raising optimizer return channel |
| `optimizer_stats` | cardinality and row-width estimates |
| `optimizer_column_stats_provider` | per-column NDV providers (Parquet-metadata tier, row-count heuristic tier) |
| `optimizer_reorder` | join-chain extraction and greedy cost-based reordering of inner joins |
| `optimizer_cost_order` | `dp_pair_beats`: the total order on DPccp candidates for one relation set (lower cost, then lower relation-set bits), so an equal-cost tie does not depend on emission order |
| `optimizer_transitive_edges` | deriving transitive equi-join edges from column equivalence classes in a join chain |
| `optimizer_tdom` | the TDOM equivalence-class graph and composite NDV |
| `optimizer_tdom_cost` | join cardinality from TDOMs over the bridging edges of a (left, right) split |
| `optimizer_tdom_card` | order-independent cardinality of a combined relation set |
| `optimizer_dpccp` | DPccp join enumeration over a join chain (with a cross-product fallback for disconnected graphs) and `reorder_joins_with_dp`, the inner-join reorder driver that picks DPccp or greedy per chain |
| `optimizer_dpccp_cost` | the DPccp bounds (`DPCCP_MIN_RELATIONS`, `DPCCP_MAX_RELATIONS`, `DPCCP_MAX_ITERATIONS`), `DPNode` (one DP table entry) and the cost of one candidate pair; `optimizer_dpccp` re-exports its names |
| `optimizer_dpccp_graph` | the DPccp relation graph: the adjacency list, connectivity, and the cross-product augmentation for disconnected graphs; `optimizer_dpccp` re-exports its names |
| `optimizer_dpccp_enum` | `emit_pair`, the three DPccp enumerators and `reconstruct_plan_from_dp`; `optimizer_dpccp` re-exports its names |
| `optimizer_dpccp_solve` | `solve_dpccp`, `solve_dpccp_with_cost` and `solve_dpccp_observed`: the literal-edge pass, the cross-product pass and the top-level synthesized-cross guard; `optimizer_dpccp` re-exports its names |
| `optimizer_dpccp_observer` | `DPccpObserver`, what the DPccp enumerators report each pass and every scored pair to; `DPCandidate`, one scored pair; `NoDPccpObserver`, the empty observer the solver uses |
| `optimizer_dpccp_diagnostic` | `solve_dpccp_with_dp_trace`: one DPccp solve recorded in a `DPccpTrace` (a report per pass, every scored partition of a target subset with the enumerator's repeats counted, the final DP table) |
| `order_advisory` | `advise_join_order`: comparing a plan's join order with the reorderer's and reporting a written order estimated costlier, without changing the plan |
| `optimizer_agg_group_fd` | eliding GROUP BY keys that are deterministic functions of other keys and recomputing them above the aggregate |
| `optimizer_eager_agg` | cross-side eager aggregation: a partial aggregate below an inner join, merged above it |
| `optimizer_partial_agg` | same-side partial aggregate pushdown below an inner join (off by default, behind `ENABLE_AGG_PUSHDOWN_BELOW_JOIN`) |
| `optimizer_sum_rewrite` | `SUM(x + C)` to `SUM(x) + C * COUNT(x)` |
| `plan_cse` | plan-level CSE: the second and later occurrence of a duplicated pure scan-bearing subtree becomes a `PLAN_CSE_REF` leaf naming the first (build side first); a hash match is replaced only when the full render and every node's output schema also match; a subtree holding a typed UDF, a UDF call or a subquery expression is never shared; `plan_cse_eliminate_forest` does the same across a list of plans. Not part of `optimizer_driver`'s order: `sdk_exec.engine_plan.optimize_for_run` (the plan `run_sql` and `run_plan` lower) calls it on the optimized plan, and lowering (`lowering.cut_shared`) cuts the canonical occurrence once and has every reference read it |
| `scan_dedup_compile` | introspection helpers, used by tests only: how many scan-bearing subtrees of a plan occur at least twice (`detect_duplicate_subtree_groups`), and how often one given hash occurs (`count_all_subtree_occurrences`); counts impure subtrees too, by hash alone; changes no plan |
| `subtree_hash_walk` | the one-pass analysis those two share (`analyze_subtrees`): purity (`plan_is_pure`), has-scan (`plan_has_scan`), per-node `structural_hash` and output-schema text, the per-hash subtree count, and `subtree_identity`; each scan-bearing node costs one render of its subtree |
| `optimizer_agg_cse` | finding a duplicated grouped aggregate subtree and replacing it with one shared in-memory source, and collapsing identical aggregate expressions within one Aggregate |
| `optimizer_scan_share` | deciding which Parquet scans share one read (`plan_scan_shares`), the dynamic-filter slot, and which scans stay Parquet sources |
| `optimizer_config` | `OptimizerConfig`: the optimizer's options and their defaults, as one value |
| `optimizer_driver` | `optimize(plan, config, deps)`: the rules above run over one logical plan in a fixed order, returning the optimized logical plan; `optimize_status`, its non-raising twin returning an `OptimizeResult`; `optimize_portable(plan, config, profile)`, the same order under a `PortableProfile` (no scalar bindings, a plan that needs an executed sub-plan refused). Every rule treats a Union as a leaf, so the driver first runs the whole order on each Union branch (reached through single-child nodes and both join sides, and recursively through nested Unions) |
| `optimizer_partition_topn` | fusing a row_number / rank, a `<= K` filter and the column drop into one PartitionTopN |
| `optimizer_count_distinct` | whether an aggregate is the streaming COUNT(DISTINCT) shape over a Parquet scan (a decision for the caller that executes it; no rewrite) |
| `optimizer_window_rewrite` | window co-location and fusion of matching PartitionBy nodes, and eliding a Sort the PartitionBy already satisfies |

It depends on `plan_ir`, `plan_expr`, `plan_stats`,
`arrow`, `kernels`, `containers`, `exec_types`,
`scan_source`, `scan_planning`, `counters`, `libc`,
`agg_api` (the COUNT(DISTINCT) column-type gates) and `async_rt`
(the join-reorder and order-advisory fire counters).

Public API: import directly from the modules. There is no facade.

Tests live in `tests/` and are welded into the library build.

## Examples

`optimize` runs the rules over one plan in their fixed order: constant folding turns `a > 1 + 2` into `a > 3`, and predicate pushdown moves the Filter into the scan. `optimize_status` returns the same plan in an `OptimizeResult` instead of raising:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from optimizer.optimizer_config import OptimizerConfig
from optimizer.optimizer_driver import optimize, optimize_status
from optimizer.optimizer_scalar_deps import ScalarDepTable
from plan_expr.expr import BIN_ADD, BIN_GT, Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan, PLAN_SCAN, SOURCE_PARQUET


def _filter_over_scan() -> LogicalPlan:
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, False))
    sb.add_field(Field("b", ArrowType.INT64, False))
    var scan = LogicalPlan.scan(String("s.parquet"), SOURCE_PARQUET, sb.build())
    var rhs = Expr.binary(
        BIN_ADD,
        Expr.literal(ScalarValue.from_int(1)),
        Expr.literal(ScalarValue.from_int(2)),
    )
    var pred = Expr.binary(BIN_GT, Expr.col_ref("a"), rhs^)
    return LogicalPlan.filter(pred^, scan^)


def _render(p: LogicalPlan) -> String:
    var s = String("")
    p.write_to(s)
    return s


def main() raises:
    var config = OptimizerConfig()
    var want = String("filter=BinaryOp(GT, ColRef(a), Literal(ScalarValue(int64, 3)))")

    var deps = ScalarDepTable()
    var out = optimize(_filter_over_scan(), config, deps)
    var text = _render(out)
    assert_equal(Int(out.tag), Int(PLAN_SCAN), text)
    assert_true(text.find(want).or_else(-1) >= 0, text)
    assert_false(deps.has_requests())

    var deps2 = ScalarDepTable()
    var result = optimize_status(_filter_over_scan(), config, deps2)
    assert_true(result.is_ok(), result.message())
    var got = result.take_plan()
    assert_true(Bool(got))
    assert_equal(_render(got.value()), text)
```

`OptimizerConfig` is the options as one value, and a non-positive row ceiling means the default. `OptimizeResult.err` carries a failure status and the refusing pass's message, never a plan:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from optimizer.optimizer_config import AGG_INMEM_MAX_ROWS_DEFAULT, OptimizerConfig
from optimizer.optimizer_result import OPTIMIZE_ERR_PASS_REFUSED, OptimizeResult


def main() raises:
    var config = OptimizerConfig()
    assert_true(config.eager_agg)
    config.agg_inmem_max_rows = 0
    assert_equal(config.agg_inmem_ceiling_rows(), AGG_INMEM_MAX_ROWS_DEFAULT)
    config.agg_inmem_max_rows = 123
    assert_equal(config.agg_inmem_ceiling_rows(), 123)

    var failed = OptimizeResult.err(OPTIMIZE_ERR_PASS_REFUSED, String("pass q refused"))
    assert_false(failed.is_ok())
    assert_equal(failed.status(), OPTIMIZE_ERR_PASS_REFUSED)
    assert_equal(failed.message(), String("pass q refused"))
    assert_false(failed.has_plan())
```
