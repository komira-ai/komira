# =============================================================================
# test_plan_wire_zone_convert.mojo — zoned timestamp literals and
# `EXPR_ZONE_CONVERT` on the plan wire
# =============================================================================
#
# docs/design/time_zone_conversion.md, sections 2 and 5 (b1). Two additions
# reach the wire, both additive:
#
#   * `WireScalar.ts_tz` (field 21, `optional string`): the zone tag of a
#     timestamp literal. Absent or empty is a naive literal, which is what a
#     plan written before the field meant, and an absent field writes no
#     bytes, so a naive literal's encoding is the one it always had.
#   * `WireExpr.zone_convert` (field 28, arm ordinal 27): a zone conversion
#     with its two zone names and its gap and fold policies.
#
# What these tests hold:
#
#   * the round trip of a zoned literal keeps its ticks and its tag;
#   * the round trip of each conversion shape, with every gap and fold value;
#   * the refusals of the decoder, by full message: a zone on a scalar that is
#     not a timestamp, an UNSPECIFIED or undeclared policy number;
#   * the plan check's refusal of every shape the child's type contradicts;
#   * the two compatibility directions. A plan from a producer that never
#     wrote the new fields decodes unchanged (the committed goldens, held by
#     test_plan_wire_golden_bytes.mojo and test_plan_wire_expr_goldens.mojo,
#     whose naive timestamp literal encodes to the same bytes it always did).
#     A decoder that predates them skips field 21 and field 28; each is
#     modelled here by clearing what such a decoder keeps.
#   * the UDF gate descends into a conversion's child.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_expr.udf_data import UDF_NULL_PROPAGATE, UDF_STABILITY_STABLE
from plan_expr.udf_type import UdfType
from plan_expr.zone_convert import ZONE_CONVERT_BAD_SHAPE
from plan_expr.zone_policy import (
    ZONE_FOLD_ERROR,
    ZONE_FOLD_LATER,
    ZONE_GAP_BEFORE_TRANSITION,
    ZONE_GAP_ERROR,
)
from plan_ir.logical_plan import ExprArray, LogicalPlan, SOURCE_PARQUET
from plan_ir.udf_ref import UdfCode, UdfRef, UDF_REF_KIND_SCALAR, CODE_FORM_PACKAGE
from proto_codec import encode_proto, decode_proto
from plan_proto.plan import (
    WireExpr,
    WirePlan,
    WirePlanEnvelope,
    WireScalar,
    ZoneFoldPolicy,
    ZoneGapPolicy,
)

from plan_wire import (
    plan_to_bytes,
    plan_from_bytes,
    plan_wire_check_udfs,
    plan_wire_check_values,
    OPTIMIZED_UDF_ARGUMENT_TYPE_MISMATCH,
)
from plan_wire.plan_wire_codec import PLAN_WIRE_MALFORMED
from plan_wire.plan_wire_vocabulary import scalar_kind_wire_name


# =============================================================================
# Fixtures
# =============================================================================


def _schema() -> Schema:
    """`n` naive, `z` zoned in UTC, `i` an integer, `f` a float."""
    var sb = SchemaBuilder()
    sb.add_field(Field("n", ArrowType.TIMESTAMP_US, True))
    var z = Field("z", ArrowType.TIMESTAMP_US, True)
    z._tz = String("UTC")
    sb.add_field(z^)
    sb.add_field(Field("i", ArrowType.INT64, True))
    sb.add_field(Field("f", ArrowType.FLOAT64, True))
    return sb.build()


def _scan() raises -> LogicalPlan:
    return LogicalPlan.scan(String("/d/t.parquet"), SOURCE_PARQUET, _schema())


def _project(var e: Expr) raises -> LogicalPlan:
    var xs = ExprArray()
    xs.append(e^)
    return LogicalPlan.project(xs^, _scan())


def _lit_plan(var v: ScalarValue) raises -> LogicalPlan:
    return _project(Expr.literal(v^))


def _col(name: String) -> Expr:
    return Expr.col_ref(name)


def _zone(
    child: String,
    zone: String,
    result_tz: String,
    gap: UInt8 = ZONE_GAP_ERROR,
    fold: UInt8 = ZONE_FOLD_ERROR,
) -> Expr:
    return Expr.zone_convert(_col(child), zone, result_tz, gap, fold)


def _localize(gap: UInt8 = ZONE_GAP_ERROR, fold: UInt8 = ZONE_FOLD_ERROR) -> Expr:
    return _zone(String("n"), String("UTC"), String("UTC"), gap, fold)


def _to_local() -> Expr:
    return _zone(String("z"), String("UTC"), String(""))


def _retag() -> Expr:
    return _zone(String("z"), String(""), String("UTC"))


def _env(p: LogicalPlan) raises -> WirePlanEnvelope:
    return decode_proto[WirePlanEnvelope](plan_to_bytes(p))


def _root(env: WirePlanEnvelope) raises -> WirePlan:
    if not env.plan:
        raise Error("fixture: the envelope carries no plan")
    return env.plan.value().copy()


def _project_expr(w: WirePlan) raises -> WireExpr:
    if not w.project or len(w.project[0].exprs) != 1:
        raise Error("fixture: the root is not a PROJECT of one expression")
    return w.project[0].exprs[0].copy()


def _with_project_expr(var env: WirePlanEnvelope, var e: WireExpr) raises -> WirePlanEnvelope:
    var w = _root(env)
    var node = w.project[0].copy()
    node.exprs[0] = e^
    w.project[0] = node^
    env.plan = Optional(w^)
    return env^


def _wire_scalar(p: LogicalPlan) raises -> WireScalar:
    var e = _project_expr(_root(_env(p)))
    if not e.literal:
        raise Error("fixture: the expression is not a literal")
    return e.literal.value().copy()


def _with_scalar(p: LogicalPlan, var s: WireScalar) raises -> List[UInt8]:
    var env = _env(p)
    var e = _project_expr(_root(env))
    e.literal = Optional(s^)
    return encode_proto[WirePlanEnvelope](_with_project_expr(env^, e^))


def _decode_error(var bytes: List[UInt8]) raises -> String:
    try:
        var p = plan_from_bytes(bytes^)
        _ = p.structural_hash()
    except e:
        return String(e)
    return String("")


def _assert_round_trips(what: String, p: LogicalPlan) raises:
    var bytes = plan_to_bytes(p)
    var back = plan_from_bytes(bytes.copy())
    assert_equal(String(back), String(p), what + ": render differs")
    assert_equal(back.structural_hash(), p.structural_hash(), what + ": hash")
    assert_true(plan_to_bytes(back) == bytes, what + ": re-encoded bytes differ")


# =============================================================================
# Zoned literals
# =============================================================================


def test_a_zoned_literal_keeps_its_ticks_and_its_tag_through_the_wire() raises:
    var tags = List[String]()
    tags.append(String("UTC"))
    tags.append(String("America/New_York"))
    var seen = List[List[UInt8]]()
    for k in range(len(tags)):
        var ticks = Int64(1709209815000250)
        var p = _lit_plan(ScalarValue.timestamp_micros_tz(ticks, tags[k]))
        _assert_round_trips(String("zoned literal ") + tags[k], p)
        var s = _wire_scalar(p)
        assert_equal(s.ts_micros, ticks, "the ticks are the instant, unchanged")
        assert_true(Bool(s.ts_tz), "a zoned literal writes ts_tz")
        assert_equal(String(s.ts_tz.value()), tags[k], "the tag on the wire")
        seen.append(plan_to_bytes(p))
    assert_true(seen[0] != seen[1], "two tags are two encodings")
    var naive = _lit_plan(ScalarValue.timestamp_micros(Int64(1709209815000250)))
    assert_true(plan_to_bytes(naive) != seen[0], "naive and zoned differ")


def test_a_zoned_literal_decodes_to_the_zoned_literal_not_a_naive_one() raises:
    var p = _lit_plan(ScalarValue.timestamp_micros_tz(Int64(7), String("UTC")))
    var back = plan_from_bytes(plan_to_bytes(p))
    var naive = _lit_plan(ScalarValue.timestamp_micros(Int64(7)))
    assert_true(String(back) != String(naive), "the tag survives the decode")
    assert_true(
        back.structural_hash() != naive.structural_hash(),
        "the zone is part of the plan's identity",
    )


def test_a_naive_literal_round_trips_naive_and_writes_no_ts_tz() raises:
    var p = _lit_plan(ScalarValue.timestamp_micros(Int64(1709209815000250)))
    _assert_round_trips(String("naive literal"), p)
    var s = _wire_scalar(p)
    assert_true(not s.ts_tz, "a naive literal leaves ts_tz absent")
    assert_equal(s.ts_micros, Int64(1709209815000250), "ticks")
    # Absent writes nothing: the same scalar with an empty string present is
    # the tag, the length and the empty payload longer (3 bytes), so the bytes
    # of a naive literal are the bytes a plan had before the field existed.
    var absent = encode_proto[WireScalar](s)
    var empty = s.copy()
    empty.ts_tz = Optional[String](String(""))
    var present = encode_proto[WireScalar](empty^)
    assert_equal(len(present), len(absent) + 3, "absent ts_tz writes no bytes")


def test_a_ts_tz_present_but_empty_decodes_naive() raises:
    var naive = _lit_plan(ScalarValue.timestamp_micros(Int64(99)))
    var s = _wire_scalar(naive)
    s.ts_tz = Optional[String](String(""))
    var back = plan_from_bytes(_with_scalar(naive, s^))
    assert_equal(String(back), String(naive), "an empty tag is naive")
    assert_equal(back.structural_hash(), naive.structural_hash(), "hash")


def test_a_ts_tz_on_a_scalar_that_is_not_a_timestamp_is_refused() raises:
    var p = _lit_plan(ScalarValue.from_int64(Int64(5)))
    var s = _wire_scalar(p)
    s.ts_tz = Optional[String](String("UTC"))
    var expected = (
        String(PLAN_WIRE_MALFORMED)
        + ": WireScalar.ts_tz on a scalar of kind "
        + scalar_kind_wire_name(Int32(s.kind.number()))
        + ": only a TIMESTAMP carries a zone"
    )
    assert_equal(_decode_error(_with_scalar(p, s^)), expected)


# =============================================================================
# Conversions
# =============================================================================


def test_each_conversion_shape_round_trips() raises:
    _assert_round_trips(String("localize"), _project(_localize()))
    _assert_round_trips(String("to-local"), _project(_to_local()))
    _assert_round_trips(String("retag"), _project(_retag()))


def test_every_gap_and_fold_policy_round_trips_and_is_the_engine_value_plus_one() raises:
    for g in range(Int(ZONE_GAP_BEFORE_TRANSITION) + 1):
        for f in range(Int(ZONE_FOLD_LATER) + 1):
            var p = _project(_localize(UInt8(g), UInt8(f)))
            _assert_round_trips(
                String("gap ") + String(g) + " fold " + String(f), p
            )
            var zc = _project_expr(_root(_env(p))).zone_convert[0].copy()
            assert_equal(zc.gap.number(), g + 1, "gap wire number")
            assert_equal(zc.fold.number(), f + 1, "fold wire number")


def test_zone_names_are_carried_as_written() raises:
    var p = _project(
        _zone(
            String("n"), String("America/New_York"), String("Asia/Kolkata")
        )
    )
    _assert_round_trips(String("named zones"), p)
    var zc = _project_expr(_root(_env(p))).zone_convert[0].copy()
    assert_equal(String(zc.zone), String("America/New_York"), "zone")
    assert_equal(String(zc.result_tz), String("Asia/Kolkata"), "result_tz")
    plan_wire_check_values(plan_from_bytes(plan_to_bytes(p)))


def test_a_conversion_of_a_zoned_literal_round_trips() raises:
    var lit = Expr.literal(
        ScalarValue.timestamp_micros_tz(Int64(3600000000), String("UTC"))
    )
    _assert_round_trips(
        String("to-local of a literal"),
        _project(Expr.zone_convert(lit^, String("UTC"), String(""))),
    )


def _refused_policy(
    var gap: ZoneGapPolicy, var fold: ZoneFoldPolicy, expected: String
) raises:
    var env = _env(_project(_localize()))
    var e = _project_expr(_root(env))
    var zc = e.zone_convert[0].copy()
    zc.gap = gap
    zc.fold = fold
    e.zone_convert[0] = zc^
    var bytes = encode_proto[WirePlanEnvelope](_with_project_expr(env^, e^))
    assert_equal(_decode_error(bytes^), expected)


def test_an_unspecified_or_undeclared_gap_policy_is_refused() raises:
    var head = String(PLAN_WIRE_MALFORMED) + ": WireZoneConvert.gap is "
    _refused_policy(
        ZoneGapPolicy(0), ZoneFoldPolicy(1),
        head + "0, which is UNSPECIFIED",
    )
    _refused_policy(
        ZoneGapPolicy(6), ZoneFoldPolicy(1),
        head + "6, which is not one of its values",
    )
    _refused_policy(
        ZoneGapPolicy(99), ZoneFoldPolicy(1),
        head + "99, which is not one of its values",
    )


def test_an_unspecified_or_undeclared_fold_policy_is_refused() raises:
    var head = String(PLAN_WIRE_MALFORMED) + ": WireZoneConvert.fold is "
    _refused_policy(
        ZoneGapPolicy(1), ZoneFoldPolicy(0),
        head + "0, which is UNSPECIFIED",
    )
    _refused_policy(
        ZoneGapPolicy(1), ZoneFoldPolicy(5),
        head + "5, which is not one of its values",
    )
    _refused_policy(
        ZoneGapPolicy(1), ZoneFoldPolicy(99),
        head + "99, which is not one of its values",
    )


def test_the_last_declared_policies_decode() raises:
    """The boundary of the refusals above: the highest wire number of each
    enum is a value, not past the end."""
    var env = _env(_project(_localize()))
    var e = _project_expr(_root(env))
    var zc = e.zone_convert[0].copy()
    zc.gap = ZoneGapPolicy(5)
    zc.fold = ZoneFoldPolicy(4)
    e.zone_convert[0] = zc^
    var back = plan_from_bytes(
        encode_proto[WirePlanEnvelope](_with_project_expr(env^, e^))
    )
    var want = _project(
        _localize(ZONE_GAP_BEFORE_TRANSITION, ZONE_FOLD_LATER)
    )
    assert_equal(String(back), String(want), "the last gap and fold")


def test_an_engine_policy_the_wire_does_not_declare_is_refused_on_encode() raises:
    var gap = String(PLAN_WIRE_MALFORMED) + ": zone gap policy 9"
    var fold = String(PLAN_WIRE_MALFORMED) + ": zone fold policy 9"
    var gap_text = String("")
    try:
        _ = plan_to_bytes(_project(_localize(UInt8(9), ZONE_FOLD_ERROR)))
    except e:
        gap_text = String(e)
    assert_equal(
        gap_text,
        gap + " is not one of the engine's ZONE_GAP_* values",
    )
    var fold_text = String("")
    try:
        _ = plan_to_bytes(_project(_localize(ZONE_GAP_ERROR, UInt8(9))))
    except e:
        fold_text = String(e)
    assert_equal(
        fold_text,
        fold + " is not one of the engine's ZONE_FOLD_* values",
    )


# =============================================================================
# The plan check: the shape against the child's type
# =============================================================================


def _shape_refusal(var e: Expr) raises -> String:
    """The refusal of the decoder (which runs the value gate) for a
    conversion that encodes fine: the codec checks no shape."""
    return _decode_error(plan_to_bytes(_project(e^)))


def test_the_three_good_shapes_pass_the_plan_check() raises:
    plan_wire_check_values(_project(_localize()))
    plan_wire_check_values(_project(_to_local()))
    plan_wire_check_values(_project(_retag()))
    assert_equal(_shape_refusal(_localize()), String(""), "localize decodes")
    assert_equal(_shape_refusal(_to_local()), String(""), "to-local decodes")
    assert_equal(_shape_refusal(_retag()), String(""), "retag decodes")


def test_a_naive_child_with_an_empty_result_tz_is_refused() raises:
    assert_equal(
        _shape_refusal(_zone(String("n"), String("UTC"), String(""))),
        String(ZONE_CONVERT_BAD_SHAPE)
        + ": a naive child with an empty result_tz converts nothing",
    )


def test_a_naive_child_with_an_empty_zone_is_refused() raises:
    assert_equal(
        _shape_refusal(_zone(String("n"), String(""), String("UTC"))),
        String(ZONE_CONVERT_BAD_SHAPE)
        + ": a localize reads its child in a zone, and zone is empty",
    )


def test_a_zoned_child_with_both_names_or_neither_is_refused() raises:
    assert_equal(
        _shape_refusal(_zone(String("z"), String("UTC"), String("UTC"))),
        String(ZONE_CONVERT_BAD_SHAPE)
        + ": a zoned child with both zone and result_tz set: a to-local"
        " leaves result_tz empty and a retag leaves zone empty",
    )
    assert_equal(
        _shape_refusal(_zone(String("z"), String(""), String(""))),
        String(ZONE_CONVERT_BAD_SHAPE)
        + ": a zoned child with zone and result_tz both empty converts nothing",
    )


def test_a_to_local_or_a_retag_with_a_policy_set_is_refused() raises:
    var want = (
        String(ZONE_CONVERT_BAD_SHAPE)
        + ": a to-local or a retag reads no gap or fold policy, so both stay"
        " GAP_ERROR and FOLD_ERROR"
    )
    assert_equal(
        _shape_refusal(
            _zone(String("z"), String("UTC"), String(""), UInt8(1), ZONE_FOLD_ERROR)
        ),
        want,
    )
    assert_equal(
        _shape_refusal(
            _zone(String("z"), String(""), String("UTC"), ZONE_GAP_ERROR, UInt8(1))
        ),
        want,
    )


def test_a_child_that_is_not_a_timestamp_is_refused() raises:
    assert_equal(
        _shape_refusal(_zone(String("i"), String("UTC"), String("UTC"))),
        String(ZONE_CONVERT_BAD_SHAPE)
        + ": the child of a zone conversion is a timestamp, got type_id="
        + String(Int(ArrowType.INT64.type_id)),
    )


# =============================================================================
# Compatibility
# =============================================================================


def test_a_decoder_that_skips_the_new_scalar_field_reads_the_same_ticks() raises:
    """An older decoder skips field 21 and keeps the rest of the scalar: the
    zone tag is lost and the ticks stay. Modelled by clearing `ts_tz`."""
    var zoned = _lit_plan(
        ScalarValue.timestamp_micros_tz(Int64(1709209815000250), String("UTC"))
    )
    var s = _wire_scalar(zoned)
    s.ts_tz = None
    var back = plan_from_bytes(_with_scalar(zoned, s^))
    var naive = _lit_plan(ScalarValue.timestamp_micros(Int64(1709209815000250)))
    assert_equal(String(back), String(naive), "the same ticks, naive")
    assert_equal(back.structural_hash(), naive.structural_hash(), "hash")


def test_a_decoder_that_skips_the_zone_convert_arm_refuses_the_expression_by_name() raises:
    """An older decoder skips field 28 and sees a WireExpr with no arm, which
    it refuses by name rather than guessing a node. Modelled by clearing the
    arm's case."""
    var env = _env(_project(_localize()))
    var e = _project_expr(_root(env))
    e._oneof0_case = 0
    var text = _decode_error(
        encode_proto[WirePlanEnvelope](_with_project_expr(env^, e^))
    )
    assert_true(
        text.startswith(PLAN_WIRE_MALFORMED), "refused as malformed: " + text
    )
    assert_true(
        String("a WireExpr with NO `node` arm set") in text,
        "refused by name: " + text,
    )


# =============================================================================
# The UDF gate descends into a conversion
# =============================================================================


def _f64() -> UdfType:
    return UdfType("y", ArrowType.FLOAT64, DType.float64, True)


def _udfs() -> List[UdfRef]:
    var args = List[UdfType]()
    args.append(UdfType("x", ArrowType.FLOAT64, DType.float64, True))
    var out = List[UdfRef]()
    out.append(
        UdfRef(
            UDF_REF_KIND_SCALAR,
            UdfCode("komira/python", CODE_FORM_PACKAGE, "m:f"),
            args^, Optional(_f64()), UDF_STABILITY_STABLE, UDF_NULL_PROPAGATE,
        )
    )
    return out^


def test_a_udf_call_under_a_zone_conversion_is_found_by_the_udf_gate() raises:
    """The wrong call: float64 declared, the int64 column `i` passed."""
    var args = List[Expr]()
    args.append(_col(String("i")))
    var bad = Expr.udf_apply(0, _f64(), args^)
    var p = _project(Expr.zone_convert(bad^, String("UTC"), String("UTC")))
    var text = String("")
    try:
        plan_wire_check_udfs(p, _udfs())
    except e:
        text = String(e)
    assert_true(
        text.startswith(OPTIMIZED_UDF_ARGUMENT_TYPE_MISMATCH),
        "the call under the conversion was not checked: " + text,
    )
    # The same conversion over a plain column holds no call and passes.
    plan_wire_check_udfs(_project(_localize()), _udfs())


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_zoned_literal_keeps_its_ticks_and_its_tag_through_the_wire]()
    suite.test[test_a_zoned_literal_decodes_to_the_zoned_literal_not_a_naive_one]()
    suite.test[test_a_naive_literal_round_trips_naive_and_writes_no_ts_tz]()
    suite.test[test_a_ts_tz_present_but_empty_decodes_naive]()
    suite.test[test_a_ts_tz_on_a_scalar_that_is_not_a_timestamp_is_refused]()
    suite.test[test_each_conversion_shape_round_trips]()
    suite.test[test_every_gap_and_fold_policy_round_trips_and_is_the_engine_value_plus_one]()
    suite.test[test_zone_names_are_carried_as_written]()
    suite.test[test_a_conversion_of_a_zoned_literal_round_trips]()
    suite.test[test_an_unspecified_or_undeclared_gap_policy_is_refused]()
    suite.test[test_an_unspecified_or_undeclared_fold_policy_is_refused]()
    suite.test[test_the_last_declared_policies_decode]()
    suite.test[test_an_engine_policy_the_wire_does_not_declare_is_refused_on_encode]()
    suite.test[test_the_three_good_shapes_pass_the_plan_check]()
    suite.test[test_a_naive_child_with_an_empty_result_tz_is_refused]()
    suite.test[test_a_naive_child_with_an_empty_zone_is_refused]()
    suite.test[test_a_zoned_child_with_both_names_or_neither_is_refused]()
    suite.test[test_a_to_local_or_a_retag_with_a_policy_set_is_refused]()
    suite.test[test_a_child_that_is_not_a_timestamp_is_refused]()
    suite.test[test_a_decoder_that_skips_the_new_scalar_field_reads_the_same_ticks]()
    suite.test[test_a_decoder_that_skips_the_zone_convert_arm_refuses_the_expression_by_name]()
    suite.test[test_a_udf_call_under_a_zone_conversion_is_found_by_the_udf_gate]()
    suite^.run()
