# =============================================================================
# test_plan_wire_row_sample.mojo — EXPR_ROW_SAMPLE on the plan wire.
# =============================================================================
#
# `Expr.row_sample_*` is carried as a `WireRowSample` (`WireExpr.row_sample`,
# field 31, arm 30): the operation (wire = engine + 1), the seed, the range
# `[lo, hi)` with `has_hi` saying whether `hi` is a bound, the sample version
# and the children. Only an OPTIMIZED plan carries it; a RAW plan refuses it.
# This file holds the codec to that shape:
#
#   * every operation round-trips through the OPTIMIZED wire, with a seed, a
#     lower bound and an upper bound at 0 and at 2^64-1, and an upper bound of
#     0 that is a bound (`has_hi` true) told apart from no bound at all;
#   * the message carries the operation as engine + 1, the sample version 1
#     and the children in order, and the numbers are pinned;
#   * a RAW plan refuses the arm on encode and on decode, by the full message,
#     and the decode refusal comes before anything else of the payload is read;
#   * an unspecified or undeclared operation, a sample version other than 1,
#     and each field or child count an operation does not hold are refused by
#     name, by the full message;
#   * a reader that does not know field 31 sees an expression with no arm;
#   * `optimized_plan_read` reports the sample expansion wherever it sits;
#   * the value gate reaches every child slot (the UDF walk's own rows are in
#     test_plan_wire_udf_walk.mojo).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import (
    Expr,
    EXPR_ROW_SAMPLE,
    RSM_IN_RANGE,
    RSM_KEY,
    RSM_MIX,
)
from plan_ir.logical_plan import LogicalPlan, ExprArray, SOURCE_PARQUET
from plan_ir.udf_ref import UdfRef
from proto_codec import encode_proto, decode_proto
from plan_proto.plan import WireExpr, WirePlan, WirePlanEnvelope
from plan_proto.plan_vocabulary import ExprTag, RowSampleOp

from plan_wire import (
    plan_to_bytes,
    plan_from_bytes,
    optimized_plan_to_bytes,
    optimized_plan_from_bytes,
    optimized_plan_read,
    PLAN_WIRE_MALFORMED,
    PLAN_WIRE_SAMPLE_VERSION_UNSUPPORTED,
    PLAN_WIRE_UNRESOLVED_COLUMN,
    PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION,
)


comptime _MAX: UInt64 = 18446744073709551615

comptime _RAW_REFUSAL: String = (
    "PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION: EXPR_ROW_SAMPLE"
    " (WireExpr.row_sample, field 31) is the expansion of a row sample, which"
    " only an optimized plan carries; a RAW plan never holds it"
)


# ---- fixtures ---------------------------------------------------------------


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, True))
    sb.add_field(Field("c", ArrowType.INT64, True))
    return sb.build()


def _scan() -> LogicalPlan:
    return LogicalPlan.scan(String("/d/t.parquet"), SOURCE_PARQUET, _schema())


def _a() -> Expr:
    return Expr.col_ref(String("a"))


def _c() -> Expr:
    return Expr.col_ref(String("c"))


def _project(var e: Expr) raises -> LogicalPlan:
    var xs = ExprArray()
    xs.append(e^)
    return LogicalPlan.project(xs^, _scan())


def _filter(var pred: Expr) -> LogicalPlan:
    return LogicalPlan.filter(pred^, _scan())


def _key(seed: UInt64) -> Expr:
    return Expr.row_sample_key(seed, _a())


def _in_range(seed: UInt64, lo: UInt64, hi: UInt64, has_hi: Bool) -> Expr:
    return Expr.row_sample_in_range(seed, lo, hi, has_hi, _a())


def _mix() -> Expr:
    return Expr.row_sample_mix(_a(), _c())


def _text(p: LogicalPlan) -> String:
    var out = String()
    p.write_to(out)
    return out^


def _no_udfs() -> List[UdfRef]:
    return List[UdfRef]()


def _round_trip(p: LogicalPlan) raises -> LogicalPlan:
    return optimized_plan_from_bytes(
        optimized_plan_to_bytes(p, _no_udfs()), _no_udfs()
    )


def _root(p: LogicalPlan) raises -> WireExpr:
    var w = decode_proto[WirePlan](optimized_plan_to_bytes(p, _no_udfs()))
    if not w.project or len(w.project[0].exprs) != 1:
        raise Error("fixture: the root is not a PROJECT of one expression")
    return w.project[0].exprs[0].copy()


def _encode_error(p: LogicalPlan) -> String:
    try:
        _ = optimized_plan_to_bytes(p, _no_udfs())
    except e:
        return String(e)
    return String()


def _optimized_error(var wire_bytes: List[UInt8]) -> String:
    try:
        _ = optimized_plan_from_bytes(wire_bytes^, _no_udfs())
    except e:
        return String(e)
    return String()


def _raw_error(var wire_bytes: List[UInt8]) -> String:
    try:
        _ = plan_from_bytes(wire_bytes^)
    except e:
        return String(e)
    return String()


def _malformed(what: String) -> String:
    return PLAN_WIRE_MALFORMED + ": " + what


# The edits `_edited_plan` makes to the one projected `WireRowSample`.
comptime _OP_ZERO = 0
comptime _OP_NINETY_NINE = 1
comptime _VERSION_ZERO = 2
comptime _VERSION_TWO = 3
comptime _NO_ARGS = 4
comptime _ONE_ARG_MORE = 5
comptime _ONE_ARG_FEWER = 6
comptime _TWO_ARGS_MORE = 7
comptime _SEED_THREE = 8
comptime _LO_FIVE = 9
comptime _HI_FIVE = 10
comptime _HAS_HI_TRUE = 11
comptime _EVERYTHING_WRONG = 12
comptime _UNEDITED = 13


def _edited_plan(p: LogicalPlan, edit: Int) raises -> WirePlan:
    """The OPTIMIZED `WirePlan` of `p` with its one projected `WireRowSample`
    edited."""
    var w = decode_proto[WirePlan](optimized_plan_to_bytes(p, _no_udfs()))
    var node = w.project[0].copy()
    var e = node.exprs[0].copy()
    var rs = e.row_sample[0].copy()
    if edit == _OP_ZERO:
        rs.op = RowSampleOp(0)
    elif edit == _OP_NINETY_NINE:
        rs.op = RowSampleOp(99)
    elif edit == _VERSION_ZERO:
        rs.sample_version = 0
    elif edit == _VERSION_TWO:
        rs.sample_version = 2
    elif edit == _NO_ARGS:
        rs.args = List[WireExpr]()
    elif edit == _ONE_ARG_MORE:
        rs.args.append(rs.args[0].copy())
    elif edit == _ONE_ARG_FEWER:
        var first = rs.args[0].copy()
        rs.args = List[WireExpr]()
        rs.args.append(first^)
    elif edit == _TWO_ARGS_MORE:
        rs.args.append(rs.args[0].copy())
        rs.args.append(rs.args[0].copy())
    elif edit == _SEED_THREE:
        rs.seed = 3
    elif edit == _LO_FIVE:
        rs.lo = 5
    elif edit == _HI_FIVE:
        rs.hi = 5
    elif edit == _HAS_HI_TRUE:
        rs.has_hi = True
    elif edit == _EVERYTHING_WRONG:
        rs.op = RowSampleOp(0)
        rs.sample_version = 0
        rs.args = List[WireExpr]()
        rs.lo = 5
    e.row_sample[0] = rs^
    node.exprs[0] = e^
    w.project[0] = node^
    return w^


def _optimized_bytes(p: LogicalPlan, edit: Int) raises -> List[UInt8]:
    return encode_proto[WirePlan](_edited_plan(p, edit))


def _raw_bytes(p: LogicalPlan, edit: Int) raises -> List[UInt8]:
    """A RAW envelope whose plan is the edited OPTIMIZED `WirePlan`."""
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(_project(_a())))
    env.plan = Optional(_edited_plan(p, edit))
    return encode_proto[WirePlanEnvelope](env)


# ---- round trips ------------------------------------------------------------


def test_every_operation_round_trips_through_the_optimized_wire() raises:
    var seeds: List[UInt64] = [UInt64(0), UInt64(1), _MAX]
    for i in range(len(seeds)):
        var key = _project(_key(seeds[i]))
        var back = _round_trip(key)
        var where = "key seed " + String(seeds[i])
        assert_equal(_text(back), _text(key), where + ": plan text")
        assert_equal(back.structural_hash(), key.structural_hash(), where)
        ref e = back.project_data_ref().exprs[0]
        assert_equal(Int(e.tag), Int(EXPR_ROW_SAMPLE), where + ": tag")
        assert_equal(Int(e.row_sample_op()), Int(RSM_KEY), where + ": op")
        assert_equal(e.row_sample_seed(), seeds[i], where + ": seed")
        assert_equal(e.row_sample_num_children(), 1, where + ": children")
    var mix = _project(_mix())
    var mix_back = _round_trip(mix)
    assert_equal(_text(mix_back), _text(mix), "mix: plan text")
    assert_equal(mix_back.structural_hash(), mix.structural_hash(), "mix")
    ref m = mix_back.project_data_ref().exprs[0]
    assert_equal(Int(m.row_sample_op()), Int(RSM_MIX), "mix: op")
    assert_equal(m.row_sample_num_children(), 2, "mix: children")
    assert_equal(Int(m.row_sample_version()), 1, "mix: sample version")


def test_a_range_keeps_its_seed_bounds_and_presence_of_the_upper_bound() raises:
    """Zero and 2^64-1 for the seed and both bounds, with `has_hi` true and
    false."""
    var seeds: List[UInt64] = [UInt64(0), _MAX]
    var los: List[UInt64] = [UInt64(0), UInt64(5), _MAX]
    var his: List[UInt64] = [UInt64(0), UInt64(5), _MAX]
    for i in range(len(seeds)):
        for j in range(len(los)):
            for k in range(len(his)):
                for h in range(2):
                    var has_hi = h == 1
                    # Without an upper bound `hi` is 0 on the wire.
                    var hi = his[k] if has_hi else UInt64(0)
                    var p = _project(_in_range(seeds[i], los[j], hi, has_hi))
                    var back = _round_trip(p)
                    var where = (
                        "seed " + String(seeds[i]) + " lo " + String(los[j])
                        + " hi " + String(hi) + " has_hi " + String(has_hi)
                    )
                    assert_equal(_text(back), _text(p), where + ": plan text")
                    assert_equal(back.structural_hash(), p.structural_hash(), where)
                    ref e = back.project_data_ref().exprs[0]
                    assert_equal(Int(e.row_sample_op()), Int(RSM_IN_RANGE), where)
                    assert_equal(e.row_sample_seed(), seeds[i], where + ": seed")
                    assert_equal(e.row_sample_lo(), los[j], where + ": lo")
                    assert_equal(e.row_sample_hi(), hi, where + ": hi")
                    assert_equal(e.row_sample_has_hi(), has_hi, where + ": has_hi")


def test_an_upper_bound_of_zero_is_a_bound_and_not_the_absence_of_one() raises:
    var bounded = _project(_in_range(UInt64(7), UInt64(0), UInt64(0), True))
    var open_ended = _project(_in_range(UInt64(7), UInt64(0), UInt64(0), False))
    var bounded_back = _round_trip(bounded)
    var open_back = _round_trip(open_ended)
    assert_true(bounded_back.project_data_ref().exprs[0].row_sample_has_hi())
    assert_false(open_back.project_data_ref().exprs[0].row_sample_has_hi())
    assert_true(bounded_back.structural_hash() != open_back.structural_hash())
    assert_true(_text(bounded_back) != _text(open_back))
    assert_true(_root(bounded).row_sample[0].has_hi)
    assert_false(_root(open_ended).row_sample[0].has_hi)


def test_each_field_of_the_sample_is_part_of_plan_identity() raises:
    var base = _round_trip(_project(_in_range(UInt64(7), UInt64(1), UInt64(9), True)))
    var other_seed = _round_trip(_project(_in_range(UInt64(8), UInt64(1), UInt64(9), True)))
    var other_lo = _round_trip(_project(_in_range(UInt64(7), UInt64(2), UInt64(9), True)))
    var other_hi = _round_trip(_project(_in_range(UInt64(7), UInt64(1), UInt64(10), True)))
    var other_child = _round_trip(
        _project(Expr.row_sample_in_range(UInt64(7), UInt64(1), UInt64(9), True, _c()))
    )
    var key = _round_trip(_project(_key(UInt64(7))))
    var h = base.structural_hash()
    assert_true(h != other_seed.structural_hash())
    assert_true(h != other_lo.structural_hash())
    assert_true(h != other_hi.structural_hash())
    assert_true(h != other_child.structural_hash())
    assert_true(h != key.structural_hash())


def test_samples_nested_in_other_samples_and_expressions_round_trip() raises:
    var nested = Expr.row_sample_key(
        UInt64(3), Expr.row_sample_mix(_a(), _c())
    )
    var p = _project(Expr.alias(nested^, String("k")))
    var back = _round_trip(p)
    assert_equal(_text(back), _text(p))
    assert_equal(back.structural_hash(), p.structural_hash())
    var pred = Expr.row_sample_in_range(
        UInt64(3), UInt64(0), _MAX, True,
        Expr.row_sample_mix(_a(), _c()),
    )
    var f = _filter(pred^)
    var fback = _round_trip(f)
    assert_equal(_text(fback), _text(f))
    assert_equal(fback.structural_hash(), f.structural_hash())


# ---- the message ------------------------------------------------------------


def test_the_message_carries_the_operation_plus_one_the_version_and_the_children() raises:
    var e = _root(_project(_in_range(UInt64(9), UInt64(2), UInt64(4), True)))
    assert_equal(e._oneof0_case, 30, "arm ordinal")
    assert_equal(len(e.row_sample), 1)
    ref rs = e.row_sample[0]
    assert_equal(rs.op.number(), Int(RSM_IN_RANGE) + 1, "op")
    assert_equal(rs.seed, UInt64(9))
    assert_equal(rs.lo, UInt64(2))
    assert_equal(rs.hi, UInt64(4))
    assert_true(rs.has_hi)
    assert_equal(Int(rs.sample_version), 1)
    assert_equal(len(rs.args), 1)
    assert_equal(rs.args[0].col_ref.value().name, "a")
    var m = _root(_project(_mix()))
    ref ms = m.row_sample[0]
    assert_equal(ms.op.number(), Int(RSM_MIX) + 1, "mix op")
    assert_equal(len(ms.args), 2)
    assert_equal(ms.args[0].col_ref.value().name, "a")
    assert_equal(ms.args[1].col_ref.value().name, "c")
    var k = _root(_project(_key(UInt64(0))))
    assert_equal(k.row_sample[0].op.number(), Int(RSM_KEY) + 1, "key op")


def test_the_wire_numbers_of_the_sample_are_pinned() raises:
    assert_equal(RowSampleOp.RSM_WIRE_UNSPECIFIED, 0)
    assert_equal(RowSampleOp.RSM_KEY, 1)
    assert_equal(RowSampleOp.RSM_IN_RANGE, 2)
    assert_equal(RowSampleOp.RSM_MIX, 3)
    assert_equal(ExprTag.EXPR_ROW_SAMPLE, 32)


# ---- the RAW context refuses the arm ----------------------------------------


def test_a_raw_plan_refuses_a_row_sample_on_encode() raises:
    var refused = String()
    try:
        _ = plan_to_bytes(_project(_key(UInt64(5))))
    except e:
        refused = String(e)
    assert_equal(refused, _RAW_REFUSAL)
    assert_true(refused.startswith(PLAN_WIRE_UNSUPPORTED_OPTIMIZER_DECISION))


def test_a_raw_plan_refuses_a_row_sample_nested_under_other_nodes_on_encode() raises:
    var refused = String()
    try:
        _ = plan_to_bytes(_filter(_in_range(UInt64(5), UInt64(0), UInt64(0), False)))
    except e:
        refused = String(e)
    assert_equal(refused, _RAW_REFUSAL)


def test_a_raw_plan_refuses_a_row_sample_on_decode() raises:
    var p = _project(_in_range(UInt64(5), UInt64(0), UInt64(8), True))
    assert_equal(_raw_error(_raw_bytes(p, _UNEDITED)), _RAW_REFUSAL)


def test_the_raw_refusal_comes_before_anything_else_of_the_payload() raises:
    """A payload with an unspecified operation, version 0, no children and a
    lower bound on a KEY is refused for the RAW context first."""
    var p = _project(_key(UInt64(5)))
    assert_equal(_raw_error(_raw_bytes(p, _EVERYTHING_WRONG)), _RAW_REFUSAL)
    assert_equal(_raw_error(_raw_bytes(p, _OP_ZERO)), _RAW_REFUSAL)
    assert_equal(_raw_error(_raw_bytes(p, _VERSION_TWO)), _RAW_REFUSAL)
    assert_equal(_raw_error(_raw_bytes(p, _NO_ARGS)), _RAW_REFUSAL)


# ---- the OPTIMIZED context refuses what a sample cannot be ------------------


def test_an_unspecified_operation_is_refused_by_name() raises:
    var p = _project(_key(UInt64(5)))
    assert_equal(
        _optimized_error(_optimized_bytes(p, _OP_ZERO)),
        "RowSampleOp: wire 0 is RSM_WIRE_UNSPECIFIED — an absent proto3 enum"
        " field is not a tag",
    )


def test_an_undeclared_operation_is_refused_by_name() raises:
    var p = _project(_key(UInt64(5)))
    assert_equal(
        _optimized_error(_optimized_bytes(p, _OP_NINETY_NINE)),
        "RowSampleOp: wire value 99 is unknown to this reader",
    )


def test_the_operation_is_refused_before_the_version_and_the_children() raises:
    var p = _project(_key(UInt64(5)))
    assert_equal(
        _optimized_error(_optimized_bytes(p, _EVERYTHING_WRONG)),
        "RowSampleOp: wire 0 is RSM_WIRE_UNSPECIFIED — an absent proto3 enum"
        " field is not a tag",
    )


def test_an_engine_operation_the_vocabulary_does_not_declare_is_refused_at_encode() raises:
    var children = List[Expr]()
    children.append(_a())
    var p = _project(
        Expr.row_sample(UInt8(3), UInt64(0), UInt64(0), UInt64(0), False, UInt32(1), children^)
    )
    assert_equal(
        _encode_error(p),
        "RowSampleOp: engine tag 3 is not in the plan wire vocabulary",
    )


def test_a_sample_version_of_zero_is_refused_by_name() raises:
    var p = _project(_key(UInt64(5)))
    assert_equal(
        _optimized_error(_optimized_bytes(p, _VERSION_ZERO)),
        "PLAN_WIRE_SAMPLE_VERSION_UNSUPPORTED: WireRowSample.sample_version 0"
        " is not a sample version this reader knows (it knows 1)",
    )


def test_a_sample_version_of_two_is_refused_by_name() raises:
    var p = _project(_in_range(UInt64(5), UInt64(0), UInt64(8), True))
    var text = _optimized_error(_optimized_bytes(p, _VERSION_TWO))
    assert_equal(
        text,
        "PLAN_WIRE_SAMPLE_VERSION_UNSUPPORTED: WireRowSample.sample_version 2"
        " is not a sample version this reader knows (it knows 1)",
    )
    assert_true(text.startswith(PLAN_WIRE_SAMPLE_VERSION_UNSUPPORTED))


def test_a_key_with_the_wrong_children_or_fields_is_refused_naming_the_field() raises:
    var p = _project(_key(UInt64(5)))
    assert_equal(
        _optimized_error(_optimized_bytes(p, _NO_ARGS)),
        _malformed(
            "WireRowSample.args carries 0 exprs on a RSM_KEY operation;"
            " exactly 1 is legal"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _ONE_ARG_MORE)),
        _malformed(
            "WireRowSample.args carries 2 exprs on a RSM_KEY operation;"
            " exactly 1 is legal"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _LO_FIVE)),
        _malformed("WireRowSample.lo is 5 on a RSM_KEY operation; it must be 0"),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _HAS_HI_TRUE)),
        _malformed(
            "WireRowSample.has_hi is true on a RSM_KEY operation; it must be"
            " false"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _HI_FIVE)),
        _malformed(
            "WireRowSample.hi is 5 on a RSM_KEY operation; it must be 0 unless"
            " has_hi is true"
        ),
    )


def test_a_range_with_the_wrong_children_or_an_orphan_upper_bound_is_refused() raises:
    var p = _project(_in_range(UInt64(5), UInt64(1), UInt64(0), False))
    assert_equal(
        _optimized_error(_optimized_bytes(p, _NO_ARGS)),
        _malformed(
            "WireRowSample.args carries 0 exprs on a RSM_IN_RANGE operation;"
            " exactly 1 is legal"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _ONE_ARG_MORE)),
        _malformed(
            "WireRowSample.args carries 2 exprs on a RSM_IN_RANGE operation;"
            " exactly 1 is legal"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _HI_FIVE)),
        _malformed(
            "WireRowSample.hi is 5 on a RSM_IN_RANGE operation; it must be 0"
            " unless has_hi is true"
        ),
    )


def test_a_mix_with_the_wrong_children_or_fields_is_refused_naming_the_field() raises:
    var p = _project(_mix())
    assert_equal(
        _optimized_error(_optimized_bytes(p, _ONE_ARG_FEWER)),
        _malformed(
            "WireRowSample.args carries 1 exprs on a RSM_MIX operation;"
            " exactly 2 is legal"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _TWO_ARGS_MORE)),
        _malformed(
            "WireRowSample.args carries 4 exprs on a RSM_MIX operation;"
            " exactly 2 is legal"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _SEED_THREE)),
        _malformed("WireRowSample.seed is 3 on a RSM_MIX operation; it must be 0"),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _LO_FIVE)),
        _malformed("WireRowSample.lo is 5 on a RSM_MIX operation; it must be 0"),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _HAS_HI_TRUE)),
        _malformed(
            "WireRowSample.has_hi is true on a RSM_MIX operation; it must be"
            " false"
        ),
    )
    assert_equal(
        _optimized_error(_optimized_bytes(p, _HI_FIVE)),
        _malformed(
            "WireRowSample.hi is 5 on a RSM_MIX operation; it must be 0 unless"
            " has_hi is true"
        ),
    )


def test_a_reader_without_field_30_refuses_the_expression_by_name() raises:
    """The bytes of a plan with a row sample, with that arm's field number
    rewritten to 1000 (a number no arm declares, as field 31 is to a reader
    built before it), decode with the arm skipped as an unknown field; the expression
    then has no `node` arm and the plan is refused as malformed."""
    var bytes = optimized_plan_to_bytes(_project(_key(UInt64(1))), _no_udfs())
    # Field 31, wire type 2: tag bytes 0xFA 0x01. Field 1000: 0xC2 0x3E.
    var at = -1
    var hits = 0
    for i in range(len(bytes) - 1):
        if bytes[i] == 0xFA and bytes[i + 1] == 0x01:
            at = i
            hits += 1
    assert_equal(hits, 1, "the plan holds exactly one field-31 tag")
    bytes[at] = 0xC2
    bytes[at + 1] = 0x3E
    var text = _optimized_error(bytes^)
    assert_true(text != "", "a plan with an unknown expression arm was accepted")
    assert_true(text.startswith(PLAN_WIRE_MALFORMED), "not refused as malformed: " + text)
    assert_true(
        String("a WireExpr with NO `node` arm set") in text,
        "the refusal does not say the arm is missing: " + text,
    )


# ---- what the read reports --------------------------------------------------


def test_the_read_reports_a_sample_expansion_in_a_projection() raises:
    var read = optimized_plan_read(
        optimized_plan_to_bytes(_project(_key(UInt64(5))), _no_udfs()), _no_udfs()
    )
    assert_true(read.sample_expansion)
    assert_equal(
        read.take_plan().structural_hash(),
        _project(_key(UInt64(5))).structural_hash(),
    )


def test_the_read_reports_a_sample_expansion_in_a_filter_predicate() raises:
    var p = _filter(_in_range(UInt64(5), UInt64(0), UInt64(8), True))
    var read = optimized_plan_read(
        optimized_plan_to_bytes(p, _no_udfs()), _no_udfs()
    )
    assert_true(read.sample_expansion)
    assert_equal(read.take_plan().structural_hash(), p.structural_hash())


def test_the_read_reports_a_sample_expansion_nested_inside_an_expression() raises:
    var p = _project(Expr.alias(Expr.row_sample_key(UInt64(5), _mix()), String("k")))
    var read = optimized_plan_read(
        optimized_plan_to_bytes(p, _no_udfs()), _no_udfs()
    )
    assert_true(read.sample_expansion)


def test_the_read_reports_no_sample_expansion_for_a_plan_without_one() raises:
    var filtered = _filter(Expr.col_ref(String("a")))
    var read = optimized_plan_read(
        optimized_plan_to_bytes(filtered, _no_udfs()), _no_udfs()
    )
    assert_false(read.sample_expansion)
    var q = _project(_a())
    var read_q = optimized_plan_read(
        optimized_plan_to_bytes(q, _no_udfs()), _no_udfs()
    )
    assert_false(read_q.sample_expansion)
    assert_equal(read_q.take_plan().structural_hash(), q.structural_hash())


def test_the_plan_a_read_returns_is_the_plan_the_bytes_form_returns() raises:
    var p = _project(Expr.row_sample_key(UInt64(5), _mix()))
    var bytes = optimized_plan_to_bytes(p, _no_udfs())
    var read = optimized_plan_read(bytes.copy(), _no_udfs())
    var plain = optimized_plan_from_bytes(bytes^, _no_udfs())
    var got = read.take_plan()
    assert_equal(got.structural_hash(), plain.structural_hash())
    assert_equal(_text(got), _text(plain))


# ---- the value gate ---------------------------------------------------------


def test_the_value_gate_reaches_every_child_of_a_sample() raises:
    """An unknown column under any child slot is refused; the same samples over
    columns the scan has round-trip."""
    var missing = String("missing")
    var key = _project(Expr.row_sample_key(UInt64(1), Expr.col_ref(missing)))
    var ranged = _project(
        Expr.row_sample_in_range(
            UInt64(1), UInt64(0), UInt64(9), True, Expr.col_ref(missing)
        )
    )
    var mix_first = _project(Expr.row_sample_mix(Expr.col_ref(missing), _c()))
    var mix_second = _project(Expr.row_sample_mix(_a(), Expr.col_ref(missing)))
    assert_true(_encode_error(key).startswith(PLAN_WIRE_UNRESOLVED_COLUMN))
    assert_true(_encode_error(ranged).startswith(PLAN_WIRE_UNRESOLVED_COLUMN))
    assert_true(_encode_error(mix_first).startswith(PLAN_WIRE_UNRESOLVED_COLUMN))
    assert_true(_encode_error(mix_second).startswith(PLAN_WIRE_UNRESOLVED_COLUMN))
    assert_equal(_encode_error(_project(_mix())), String())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
