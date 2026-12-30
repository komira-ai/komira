# =============================================================================
# test_zone_convert_utc.mojo: the EXPR_ZONE_CONVERT projection arm, "UTC" only
# =============================================================================
#
# In UTC all three shapes (localize, to-local, retag) keep the tick count and
# the validity of the child, under the child's own timestamp unit. Any other
# zone, as the zone or as the result zone, is refused by name, and so is a child
# that is not a timestamp.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from batch_eval.eval_column import _eval_column_expr
from byte_buffer.heap_region import HeapRegion
from batch_eval.predicate_null_scope import predicate_null_scope_unhandled_tag
from plan_expr.expr import BIN_GT, Expr
from plan_expr.scalar_value import ScalarValue


def _units() -> List[ArrowType]:
    return [
        ArrowType.TIMESTAMP_S,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_US,
        ArrowType.TIMESTAMP_NS,
    ]


def _ticks() -> List[Int64]:
    """A pre-epoch tick with a sub-second part, the epoch, a post-epoch tick
    and a large one."""
    return [
        Int64(-1_500_000_123),
        Int64(0),
        Int64(1_709_164_800_007),
        Int64(4_102_444_800_999),
    ]


def _batch(
    at: ArrowType, vals: List[Int64], null_rows: List[Int], zone: String
) raises -> RecordBatch:
    """One timestamp column `t` of unit `at`, zoned by `zone` ("" is naive),
    with the rows in `null_rows` NULL. The tag goes on the column, as the
    parquet reader leaves it."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(vals))
    for i in range(len(vals)):
        arr.set(i, vals[i])
    for k in range(len(null_rows)):
        arr._set_null(null_rows[k])
    var sb = SchemaBuilder()
    if zone.byte_length() > 0:
        sb.add_field(Field.timestamp(String("t"), at, zone, True))
    else:
        sb.add_field(Field(String("t"), at, True))
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(Column.from_primitive_with_arrow_type[DType.int64](arr^, at))
    return rbb.build(sb.build())


def _convert(zone: String, result_tz: String) -> Expr:
    return Expr.zone_convert(Expr.col_ref(String("t")), zone, result_tz)


def _raise_text(e: Expr, batch: RecordBatch) -> String:
    try:
        _ = _eval_column_expr(e, batch)
    except err:
        return String(err)
    return String("")


def _assert_same_ticks(got: Column[HeapRegion], vals: List[Int64], at: ArrowType) raises:
    assert_true(got.arrow_type == at, "the result keeps the child's unit")
    var arr = got.as_primitive[DType.int64]()
    assert_equal(arr.length, len(vals))
    for i in range(len(vals)):
        assert_equal(Int(arr.get(i)), Int(vals[i]), "row " + String(i))


def test_localize_keeps_ticks_over_every_unit() raises:
    var units = _units()
    for u in range(len(units)):
        var b = _batch(units[u], _ticks(), List[Int](), String(""))
        var out = _eval_column_expr(_convert(String("UTC"), String("UTC")), b)
        _assert_same_ticks(out, _ticks(), units[u])


def test_to_local_keeps_ticks_over_every_unit() raises:
    var units = _units()
    for u in range(len(units)):
        var b = _batch(units[u], _ticks(), List[Int](), String("UTC"))
        var out = _eval_column_expr(_convert(String("UTC"), String("")), b)
        _assert_same_ticks(out, _ticks(), units[u])


def test_retag_keeps_ticks_over_every_unit() raises:
    var units = _units()
    for u in range(len(units)):
        var b = _batch(units[u], _ticks(), List[Int](), String("UTC"))
        var out = _eval_column_expr(_convert(String(""), String("UTC")), b)
        _assert_same_ticks(out, _ticks(), units[u])


def test_pre_epoch_ticks_with_a_sub_second_part_are_unchanged() raises:
    var vals: List[Int64] = [Int64(-1), Int64(-999_999), Int64(-1_000_001)]
    var b = _batch(ArrowType.TIMESTAMP_US, vals, List[Int](), String(""))
    var out = _eval_column_expr(_convert(String("UTC"), String("UTC")), b)
    _assert_same_ticks(out, vals, ArrowType.TIMESTAMP_US)


def test_the_int64_extremes_are_unchanged_in_every_shape() raises:
    """The UTC offset is 0, so no shape can overflow: the smallest and the
    largest tick an int64 holds come back as they went in."""
    var vals: List[Int64] = [Int64.MIN, Int64.MIN + 1, Int64.MAX - 1, Int64.MAX]
    var naive = _batch(ArrowType.TIMESTAMP_NS, vals, List[Int](), String(""))
    var zoned = _batch(ArrowType.TIMESTAMP_NS, vals, List[Int](), String("UTC"))
    var localized = _eval_column_expr(_convert(String("UTC"), String("UTC")), naive)
    _assert_same_ticks(localized, vals, ArrowType.TIMESTAMP_NS)
    var local = _eval_column_expr(_convert(String("UTC"), String("")), zoned)
    _assert_same_ticks(local, vals, ArrowType.TIMESTAMP_NS)
    var retagged = _eval_column_expr(_convert(String(""), String("UTC")), zoned)
    _assert_same_ticks(retagged, vals, ArrowType.TIMESTAMP_NS)


def test_nulls_stay_null_with_the_child_null_count() raises:
    var rows: List[Int] = [0, 2]
    var b = _batch(ArrowType.TIMESTAMP_MS, _ticks(), rows, String("UTC"))
    var out = _eval_column_expr(_convert(String("UTC"), String("UTC")), b)
    assert_equal(out.null_count(), 2, "two NULLs in, two NULLs out")
    assert_true(out.is_null_at(0))
    assert_true(not out.is_null_at(1))
    assert_true(out.is_null_at(2))
    assert_true(not out.is_null_at(3))
    var arr = out.as_primitive[DType.int64]()
    assert_equal(Int(arr.get(1)), Int(_ticks()[1]))
    assert_equal(Int(arr.get(3)), Int(_ticks()[3]))


def test_a_sliced_child_is_read_from_its_offset() raises:
    var rows: List[Int] = [1, 3]
    var whole = _batch(ArrowType.TIMESTAMP_US, _ticks(), rows, String("UTC"))
    var sliced = whole.column_at(0).slice(1, 3)
    var sb = SchemaBuilder()
    sb.add_field(Field.timestamp(String("t"), ArrowType.TIMESTAMP_US, String("UTC"), True))
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(sliced^)
    var b = rbb.build(sb.build())
    var out = _eval_column_expr(_convert(String("UTC"), String("UTC")), b)
    assert_equal(out.length(), 3)
    assert_equal(out.null_count(), 2, "rows 1 and 3 of the source are NULL")
    assert_true(out.is_null_at(0))
    assert_true(not out.is_null_at(1))
    assert_true(out.is_null_at(2))
    var arr = out.as_primitive[DType.int64]()
    assert_equal(Int(arr.get(1)), Int(_ticks()[2]), "the window starts at row 1")


def test_a_non_utc_zone_is_refused_at_the_kernel() raises:
    var b = _batch(ArrowType.TIMESTAMP_US, _ticks(), List[Int](), String(""))
    assert_equal(
        _raise_text(_convert(String("America/New_York"), String("UTC")), b),
        String(
            'ZONE_CONVERT_NOT_SERVED: time zone "America/New_York" is not'
            ' served yet: only "UTC" is'
        ),
    )


def test_a_non_utc_result_zone_is_refused_at_the_kernel() raises:
    var b = _batch(ArrowType.TIMESTAMP_US, _ticks(), List[Int](), String("UTC"))
    assert_equal(
        _raise_text(_convert(String("UTC"), String("Asia/Tokyo")), b),
        String(
            'ZONE_CONVERT_NOT_SERVED: time zone "Asia/Tokyo" is not served'
            ' yet: only "UTC" is'
        ),
    )


def test_a_non_timestamp_child_is_refused_by_name() raises:
    var arr = PrimitiveArray[DType.int64].allocate_nullable(2)
    arr.set(0, Int64(1))
    arr.set(1, Int64(2))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("t"), ArrowType.INT64, True))
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var b = rbb.build(sb.build())
    assert_equal(
        _raise_text(_convert(String("UTC"), String("UTC")), b),
        String("PipelineCompiler: EXPR_ZONE_CONVERT child must be TIMESTAMP_*, got type_id=")
        + String(Int(ArrowType.INT64.type_id)),
    )


def test_a_predicate_over_a_conversion_has_a_derivable_null_scope() raises:
    var b = _batch(ArrowType.TIMESTAMP_US, _ticks(), List[Int](), String("UTC"))
    var pred = Expr.binary(
        BIN_GT,
        _convert(String("UTC"), String("UTC")),
        Expr.literal(ScalarValue.timestamp_micros(Int64(0))),
    )
    assert_equal(
        predicate_null_scope_unhandled_tag(pred, b.schema), -1,
        "the walk descends into the converted column",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
