# =============================================================================
# test_format_versions.mojo
# =============================================================================
#
# The OPTIMIZED `format_version` follows what the plan holds: 1 for a plan with
# no sample expansion, 2 for a plan that carries `EXPR_ROW_SAMPLE`
# (docs/design/optimized_plan.md §9.2). Formats change additively (B8): a new
# release reads old data and the previous release meets new data by name. What
# each test proves:
#
#   New release on old data. The frozen version-1 plan is
#   tests/test_optimized_golden.mojo (`test_producer_writes_the_golden_bytes`,
#   `test_golden_is_admitted`, `test_golden_reads_with_the_generic_decoder`),
#   which this slice leaves unchanged.
#   test_a_plan_without_the_sample_expansion_is_produced_at_version_1: a plan
#     with no row-sample arm is written with format_version 1 and admitted.
#
#   Previous release on new data.
#   test_a_plan_with_the_sample_expansion_is_produced_at_version_2: a plan with
#     a KEY row-sample over a column is written with format_version 2 and
#     admitted by this reader, with the arm intact.
#   test_the_previous_release_refuses_a_version_2_header: that header decodes
#     here, and the previous release's accepted set ({1}) refuses it by name
#     with the whole text.
#
#   Understated version.
#   test_a_version_1_header_over_a_body_with_the_sample_expansion_is_refused: the
#     same plan under a header rewritten to format_version 1 with a digest
#     recomputed for it is OPTIMIZED_PLAN_VERSION_UNSUPPORTED naming the
#     sample expansion (whole text).
#
#   The accepted set.
#   test_version_2_is_in_the_accepted_set: optimized_plan_format_versions()
#     holds OPTIMIZED_PLAN_FORMAT_VERSION_2 and still holds version 1.
# =============================================================================

from std.testing import assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from optimized_plan import (
    admit_optimized_plan,
    encode_canonical,
    optimized_plan_digest,
    produce_optimized_plan,
)
from optimized_plan_header import (
    OPTIMIZED_PLAN_FORMAT_VERSION_1,
    OPTIMIZED_PLAN_FORMAT_VERSION_2,
    OPTIMIZED_PLAN_VERSION_UNSUPPORTED,
    check_optimized_plan_format_version,
    decode_optimized_plan_header,
    optimized_plan_format_versions,
)
from plan_expr.expr import Expr
from plan_ir.logical_plan import SOURCE_PARQUET, ExprArray, LogicalPlan
from plan_proto.optimized_plan import OptimizedPlan, ProducerStamp
from proto_codec import decode_proto


def _stamp() -> ProducerStamp:
    var build = List[UInt8]()
    var config = List[UInt8]()
    for _ in range(32):
        build.append(0xAB)
        config.append(0x11)
    return ProducerStamp(build^, 1, config^, "komira/mojo-sdk")


def _no_revocations() -> List[List[UInt8]]:
    return List[List[UInt8]]()


def _scan() -> LogicalPlan:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    return LogicalPlan.scan("/d/t.parquet", SOURCE_PARQUET, sb.build())


def _plain_plan() -> LogicalPlan:
    var exprs = ExprArray()
    exprs.append(Expr.col_ref("id"))
    return LogicalPlan.project(exprs^, _scan())


def _sampled_plan() -> LogicalPlan:
    var exprs = ExprArray()
    exprs.append(Expr.row_sample_key(UInt64(7), Expr.col_ref("id")))
    return LogicalPlan.project(exprs^, _scan())


def test_a_plan_without_the_sample_expansion_is_produced_at_version_1() raises:
    var bytes = produce_optimized_plan(_plain_plan(), _stamp())
    assert_equal(decode_optimized_plan_header(bytes.copy()).format_version, OPTIMIZED_PLAN_FORMAT_VERSION_1)
    var admitted = admit_optimized_plan(bytes^, _no_revocations())
    assert_equal(admitted.header.format_version, OPTIMIZED_PLAN_FORMAT_VERSION_1)
    assert_equal(String(admitted.plan), String(_plain_plan()))


def test_a_plan_with_the_sample_expansion_is_produced_at_version_2() raises:
    var bytes = produce_optimized_plan(_sampled_plan(), _stamp())
    assert_equal(decode_optimized_plan_header(bytes.copy()).format_version, OPTIMIZED_PLAN_FORMAT_VERSION_2)
    var admitted = admit_optimized_plan(bytes^, _no_revocations())
    assert_equal(admitted.header.format_version, OPTIMIZED_PLAN_FORMAT_VERSION_2)
    assert_equal(String(admitted.plan), String(_sampled_plan()))
    assert_equal(admitted.plan.structural_hash(), _sampled_plan().structural_hash())


def test_the_previous_release_refuses_a_version_2_header() raises:
    var bytes = produce_optimized_plan(_sampled_plan(), _stamp())
    var header = decode_optimized_plan_header(bytes^)
    # The accepted set of the release before version 2 existed, held here as a literal.
    var previous_release: List[UInt32] = [UInt32(1)]
    var message = String("")
    try:
        check_optimized_plan_format_version(header.format_version, previous_release)
    except e:
        message = String(e)
    assert_equal(
        message,
        OPTIMIZED_PLAN_VERSION_UNSUPPORTED + ": format_version 2 is not in this reader's accepted set {1}",
    )


def test_a_version_1_header_over_a_body_with_the_sample_expansion_is_refused() raises:
    var bytes = produce_optimized_plan(_sampled_plan(), _stamp())
    var header = decode_proto[OptimizedPlan](bytes^)
    header.format_version = OPTIMIZED_PLAN_FORMAT_VERSION_1
    # The digest covers the header's format_version, so it is recomputed: the
    # refusal is the version one, not a digest mismatch.
    var body = header.body.copy()
    header.plan_digest = optimized_plan_digest(Span(body), header)
    var message = String("")
    try:
        _ = admit_optimized_plan(encode_canonical(header), _no_revocations())
    except e:
        message = String(e)
    assert_equal(
        message,
        OPTIMIZED_PLAN_VERSION_UNSUPPORTED
        + ": format_version 1 does not include the sample expansion (WireExpr.row_sample, field 30);"
        + " a plan that carries it declares format_version 2",
    )


def test_version_2_is_in_the_accepted_set() raises:
    var versions = optimized_plan_format_versions()
    var has_1 = False
    var has_2 = False
    for i in range(len(versions)):
        if versions[i] == OPTIMIZED_PLAN_FORMAT_VERSION_1:
            has_1 = True
        if versions[i] == OPTIMIZED_PLAN_FORMAT_VERSION_2:
            has_2 = True
    assert_true(has_1)
    assert_true(has_2)


def main() raises:
    test_a_plan_without_the_sample_expansion_is_produced_at_version_1()
    test_a_plan_with_the_sample_expansion_is_produced_at_version_2()
    test_the_previous_release_refuses_a_version_2_header()
    test_a_version_1_header_over_a_body_with_the_sample_expansion_is_refused()
    test_version_2_is_in_the_accepted_set()
    print("test_format_versions: 5 passed")
