# =============================================================================
# test_plan_wire_null_string.mojo — the string-typed NULL literal on the plan
# wire (`WireScalar.null_kind`, field 21).
# =============================================================================
#
# A string-typed NULL round-trips as itself, a NULL typed by a DType writes no
# field 21 (so every plan written before the field existed has the same
# bytes), an absent field 21 decodes as the legacy NULL, and a `null_kind`
# that is neither absent nor the string kind is refused by name.
# =============================================================================

from std.collections import Optional
from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan, ExprArray, SOURCE_PARQUET

from proto_codec import encode_proto, decode_proto
from plan_proto.plan import WireExpr, WirePlan, WirePlanEnvelope
from plan_proto.plan_vocabulary import ScalarKind

from plan_wire import plan_to_bytes, plan_from_bytes
from plan_wire.plan_wire_codec import PLAN_WIRE_MALFORMED


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, True))
    return sb.build()


def _project_literal(var sv: ScalarValue) raises -> LogicalPlan:
    var scan = LogicalPlan.scan(
        String("/d/t.parquet"), SOURCE_PARQUET, _schema()
    )
    var xs = ExprArray()
    xs.append(Expr.literal(sv^))
    return LogicalPlan.project(xs^, scan^)


def _literal_null_kind_number(bytes: List[UInt8]) raises -> Int:
    """`null_kind` of the one projected literal, read off the wire message:
    -1 when the field is absent."""
    var env = decode_proto[WirePlanEnvelope](bytes.copy())
    var w = env.plan.value().copy()
    var e = w.project[0].exprs[0].copy()
    if not e.literal.value().null_kind:
        return -1
    return Int(e.literal.value().null_kind.value().number())


def _with_null_kind(
    plan: LogicalPlan, wire: Optional[Int]
) raises -> List[UInt8]:
    """`plan`'s bytes with the literal's `null_kind` set to `wire`, or absent
    when `wire` is None."""
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(plan))
    var w = env.plan.value().copy()
    var node = w.project[0].copy()
    var e = node.exprs[0].copy()
    var s = e.literal.value().copy()
    if wire:
        s.null_kind = Optional(ScalarKind(wire.value()))
    else:
        s.null_kind = None
    e.literal = Optional(s^)
    node.exprs[0] = e^
    w.project[0] = node^
    env.plan = Optional(w^)
    return encode_proto[WirePlanEnvelope](env)


def _refusal(var bytes: List[UInt8]) raises -> String:
    try:
        var p = plan_from_bytes(bytes^)
        _ = p.structural_hash()
    except e:
        return String(e)
    return String("")


def test_string_null_round_trips_as_a_string_null() raises:
    var plan = _project_literal(ScalarValue.null_string())
    var back = plan_from_bytes(plan_to_bytes(plan))
    assert_equal(back.structural_hash(), plan.structural_hash())


def test_string_null_is_written_as_the_string_kind() raises:
    """Wire `ScalarKind` 5 is SCALAR_KIND_STRING (engine 4, offset by one)."""
    var plan = _project_literal(ScalarValue.null_string())
    assert_equal(_literal_null_kind_number(plan_to_bytes(plan)), 5)


def test_string_null_differs_from_untyped_null_on_the_wire() raises:
    var typed = _project_literal(ScalarValue.null_string())
    var untyped = _project_literal(ScalarValue())
    assert_true(plan_to_bytes(typed) != plan_to_bytes(untyped))
    var back = plan_from_bytes(plan_to_bytes(untyped))
    assert_equal(back.structural_hash(), untyped.structural_hash())
    assert_true(back.structural_hash() != typed.structural_hash())


def test_dtype_typed_null_writes_no_null_kind() raises:
    """A NULL typed by a DType keeps its bytes: field 21 is not written."""
    var plan = _project_literal(ScalarValue.null(DType.int64))
    assert_equal(_literal_null_kind_number(plan_to_bytes(plan)), -1)
    var back = plan_from_bytes(plan_to_bytes(plan))
    assert_equal(back.structural_hash(), plan.structural_hash())
    var untyped = _project_literal(ScalarValue())
    assert_equal(_literal_null_kind_number(plan_to_bytes(untyped)), -1)


def test_absent_null_kind_decodes_as_the_legacy_null() raises:
    """A message with no field 21 decodes as the DType-typed NULL it always
    was, and is not a string-typed NULL: it is the bytes of a plan from before
    the field. A string-typed NULL's plan with the field dropped is refused,
    since its carried output schema says string."""
    var plan = _project_literal(ScalarValue.null(DType.int64))
    var bytes = _with_null_kind(plan, None)
    assert_equal(_refusal(bytes.copy()), "")
    var back = plan_from_bytes(bytes^)
    assert_equal(back.structural_hash(), plan.structural_hash())
    var typed = _project_literal(ScalarValue.null_string())
    var text = _refusal(_with_null_kind(typed, None))
    assert_true(text.startswith("PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED"), text)


def test_unknown_null_kind_is_refused_by_name() raises:
    var plan = _project_literal(ScalarValue.null_string())
    var text = _refusal(_with_null_kind(plan, 77))
    assert_true(text.startswith(PLAN_WIRE_MALFORMED), text)
    assert_true("WireScalar.null_kind" in text, text)
    assert_true("77" in text, text)


def test_dtype_and_unspecified_null_kinds_are_refused_by_name() raises:
    """Wire 1 (SCALAR_KIND_DTYPE) and an explicit 0 are not spellings of an
    absent field."""
    var plan = _project_literal(ScalarValue.null_string())
    for wire in [1, 0]:
        var text = _refusal(_with_null_kind(plan, wire))
        assert_true(text.startswith(PLAN_WIRE_MALFORMED), text)
        assert_true("WireScalar.null_kind" in text, text)


def test_string_null_kind_on_a_value_or_a_typed_null_is_refused_by_name() raises:
    """The string kind on an int64 value, or on a NULL typed int64, is a
    scalar that says two types at once; it is refused, never read as one."""
    var value = _project_literal(ScalarValue.from_int64(5))
    var text = _refusal(_with_null_kind(value, 5))
    assert_true(
        text.startswith(
            PLAN_WIRE_MALFORMED + ": WireScalar.null_kind is the string kind on"
            " a scalar that is not an untyped NULL"
        ),
        text,
    )
    var typed = _project_literal(ScalarValue.null(DType.int64))
    assert_equal(_refusal(_with_null_kind(typed, 5)), text)


def test_an_engine_null_kind_without_a_wire_number_is_refused_at_encode() raises:
    var sv = ScalarValue()
    sv.null_kind = UInt8(99)
    var plan = _project_literal(sv^)
    var text = String("")
    try:
        _ = plan_to_bytes(plan)
    except e:
        text = String(e)
    assert_true(text.startswith(PLAN_WIRE_MALFORMED), text)
    assert_true("engine null kind 99 has no wire number" in text, text)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
