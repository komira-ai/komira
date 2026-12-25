# =============================================================================
# A union branch narrower than the union: decoded; wider or of another type:
# refused
# =============================================================================
#
# The decoder holds every branch of a PLAN_UNION to the union's own output
# schema (`_check_union_branches`). A branch column that is NOT NULL under a
# nullable union column is admitted (plan_wire_union_branch): its rows are
# rows the union promised. SQL makes such a union from `SELECT id, ti FROM A
# UNION ALL SELECT id, 1 FROM B`. A nullable branch column under a NOT NULL
# union column, a branch column of another type and a branch column of
# another name are still refused.
#
# What the tests prove:
#   * test_a_not_null_branch_under_a_nullable_union_decodes: the plan's bytes
#     decode; the union keeps its nullable column and the branch its NOT NULL
#     one. Catches a decoder that refuses the union SQL's UNION ALL of a
#     nullable column and a literal builds.
#   * test_a_nullable_branch_under_a_not_null_union_is_refused: refused with
#     PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED naming the branch, the union's schema
#     and the branch's own. Catches a check that ignores nullability.
#   * test_a_branch_of_another_type_is_refused,
#     test_a_branch_of_another_name_is_refused: refused although the union's
#     column is nullable. Catches a check widened past nullability.
#   * test_a_branch_of_another_width_is_read_as_it_is: a branch with another
#     column count is returned unchanged, so the comparison refuses it.
from std.memory import OwnedPointer
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_ir.logical_plan import LogicalPlan, SOURCE_PARQUET

from plan_wire import plan_from_bytes, plan_to_bytes
from plan_wire.plan_wire_codec import PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED
from plan_wire.plan_wire_union_branch import branch_schema_under_union


def _schema(a_name: String, a_type: ArrowType, a_nullable: Bool) -> Schema:
    """Two columns: `a_name` of `a_type` (nullable as said), then `b`, a
    nullable FLOAT64."""
    var sb = SchemaBuilder()
    sb.add_field(Field(a_name, a_type, a_nullable))
    sb.add_field(Field("b", ArrowType.FLOAT64, True))
    return sb.build()


def _union(var first: Schema, var second: Schema, var `union`: Schema) raises -> LogicalPlan:
    """A union of two Parquet scans of the schemas given, advertising
    `union`."""
    var children = List[OwnedPointer[LogicalPlan]]()
    children.append(OwnedPointer(LogicalPlan.scan(String("first.parquet"), SOURCE_PARQUET, first^)))
    children.append(OwnedPointer(LogicalPlan.scan(String("second.parquet"), SOURCE_PARQUET, second^)))
    return LogicalPlan.union(children^, `union`^)


def _decode_error(p: LogicalPlan) raises -> String:
    """The text decoding `p`'s bytes raised, or "" when it decoded."""
    try:
        _ = plan_from_bytes(plan_to_bytes(p))
    except e:
        return String(e)
    return String("")


def _text(name: String, t: ArrowType, nullable: Bool) -> String:
    """A column as the decoder's schema text writes it."""
    return name + ":" + String(t.type_id) + ":" + ("N" if nullable else "-")


def test_a_not_null_branch_under_a_nullable_union_decodes() raises:
    var p = _union(
        _schema("a", ArrowType.INT64, True),
        _schema("a", ArrowType.INT64, False),
        _schema("a", ArrowType.INT64, True),
    )
    var back = plan_from_bytes(plan_to_bytes(p))
    assert_true(back.output_schema.field_at(0).nullable)
    ref d = back.union_data_ref()
    assert_equal(len(d.children), 2)
    assert_true(d.children[0][].output_schema.field_at(0).nullable)
    assert_false(d.children[1][].output_schema.field_at(0).nullable)


def test_a_nullable_branch_under_a_not_null_union_is_refused() raises:
    var p = _union(
        _schema("a", ArrowType.INT64, False),
        _schema("a", ArrowType.INT64, True),
        _schema("a", ArrowType.INT64, False),
    )
    var b = _text("b", ArrowType.FLOAT64, True)
    var want = (
        String(PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED)
        + ": PLAN_UNION branch 1 of 2 does not advertise the union's own output schema. union=["
        + _text("a", ArrowType.INT64, False) + ", " + b + "] branch=["
        + _text("a", ArrowType.INT64, True) + ", " + b + "]. "
    )
    var got = _decode_error(p)
    assert_true(got.startswith(want), got)


def test_a_branch_of_another_type_is_refused() raises:
    var p = _union(
        _schema("a", ArrowType.INT64, True),
        _schema("a", ArrowType.INT32, False),
        _schema("a", ArrowType.INT64, True),
    )
    var b = _text("b", ArrowType.FLOAT64, True)
    var want = (
        String(PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED)
        + ": PLAN_UNION branch 1 of 2 does not advertise the union's own output schema. union=["
        + _text("a", ArrowType.INT64, True) + ", " + b + "] branch=["
        + _text("a", ArrowType.INT32, False) + ", " + b + "]. "
    )
    var got = _decode_error(p)
    assert_true(got.startswith(want), got)


def test_a_branch_of_another_name_is_refused() raises:
    var p = _union(
        _schema("a", ArrowType.INT64, True),
        _schema("z", ArrowType.INT64, False),
        _schema("a", ArrowType.INT64, True),
    )
    var b = _text("b", ArrowType.FLOAT64, True)
    var want = (
        String(PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED)
        + ": PLAN_UNION branch 1 of 2 does not advertise the union's own output schema. union=["
        + _text("a", ArrowType.INT64, True) + ", " + b + "] branch=["
        + _text("z", ArrowType.INT64, False) + ", " + b + "]. "
    )
    var got = _decode_error(p)
    assert_true(got.startswith(want), got)


def test_a_branch_of_another_width_is_read_as_it_is() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, False))
    var one = sb.build()
    var read = branch_schema_under_union(one, _schema("a", ArrowType.INT64, True))
    assert_equal(read.num_columns(), 1)
    assert_false(read.field_at(0).nullable)
    var same = branch_schema_under_union(
        _schema("a", ArrowType.INT64, False), _schema("a", ArrowType.INT64, False)
    )
    assert_false(same.field_at(0).nullable)
    assert_true(same.field_at(1).nullable)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_not_null_branch_under_a_nullable_union_decodes]()
    suite.test[test_a_nullable_branch_under_a_not_null_union_is_refused]()
    suite.test[test_a_branch_of_another_type_is_refused]()
    suite.test[test_a_branch_of_another_name_is_refused]()
    suite.test[test_a_branch_of_another_width_is_read_as_it_is]()
    suite^.run()
