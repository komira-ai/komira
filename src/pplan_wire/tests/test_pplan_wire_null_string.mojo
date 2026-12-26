# =============================================================================
# test_pplan_wire_null_string.mojo: the positional physical-plan codec has no
# place for a string-typed NULL, so it refuses one by name instead of writing
# an untyped NULL; the comparator tells the two apart.
# =============================================================================

from std.testing import assert_true, assert_false

from containers.slab import Slab
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from physical_plan.physical_plan import MorselOp, ParquetSourceData
from pplan_wire import (
    PPLAN_WIRE_BAD_ENUM,
    pplan_to_bytes,
    pplan_from_bytes,
    pplan_fields_equal,
    scalars_equal,
)


def _source() raises -> ParquetSourceData:
    return ParquetSourceData(String("events.parquet"), None, None)


def _ops_filtering_on(var lit: ScalarValue) raises -> Slab[MorselOp]:
    var ops = Slab[MorselOp]()
    ops.append(MorselOp.filter(Expr.literal(lit^)))
    return ops^


def test_encoder_refuses_a_string_null_by_name() raises:
    var pq = _source()
    var ops = _ops_filtering_on(ScalarValue.null_string())
    var text = String("")
    try:
        _ = pplan_to_bytes(pq, ops)
    except e:
        text = String(e)
    assert_true(text.startswith(PPLAN_WIRE_BAD_ENUM), text)
    assert_true("scalar null kind" in text, text)


def test_encoder_still_writes_the_other_nulls() raises:
    var pq = _source()
    var untyped = _ops_filtering_on(ScalarValue())
    var typed = _ops_filtering_on(ScalarValue.null(DType.int64))
    var a = pplan_from_bytes(pplan_to_bytes(pq, untyped))
    var b = pplan_from_bytes(pplan_to_bytes(pq, typed))
    assert_true(pplan_fields_equal(pq, untyped, a.pq_data, a.ops))
    assert_true(pplan_fields_equal(pq, typed, b.pq_data, b.ops))


def test_comparator_tells_the_string_null_from_the_untyped_null() raises:
    assert_true(
        scalars_equal(ScalarValue.null_string(), ScalarValue.null_string())
    )
    assert_false(scalars_equal(ScalarValue.null_string(), ScalarValue()))
    assert_false(scalars_equal(ScalarValue(), ScalarValue.null_string()))
    assert_true(scalars_equal(ScalarValue(), ScalarValue()))


def main() raises:
    test_encoder_refuses_a_string_null_by_name()
    test_encoder_still_writes_the_other_nulls()
    test_comparator_tells_the_string_null_from_the_untyped_null()
    print("all pplan_wire null string tests passed")
