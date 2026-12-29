# `check_schema_unchanged`: columns compared by name and Arrow type, the first
# difference named, order and nullability not compared. Each refusal is
# asserted by its full message.

from std.testing import TestSuite, assert_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from db_source import check_schema_unchanged


comptime _WHERE = "sqlite:/data/shop.db table=orders"


def _schema(names: List[String], types: List[ArrowType]) -> Schema:
    var b = SchemaBuilder()
    for i in range(len(names)):
        b.add_field(Field(names[i], types[i], True))
    return b.build()


def _orders() -> Schema:
    var names: List[String] = ["id", "region", "cents"]
    var types: List[ArrowType] = [
        ArrowType.INT64,
        ArrowType.STRING,
        ArrowType.FLOAT64,
    ]
    return _schema(names, types)


def _error(learned: Schema, now: Schema) -> String:
    try:
        check_schema_unchanged(learned, now, _WHERE)
    except e:
        return String(e)
    return String("<no error>")


def test_the_same_columns_are_unchanged() raises:
    check_schema_unchanged(_orders(), _orders(), _WHERE)


def test_two_empty_schemas_are_unchanged() raises:
    check_schema_unchanged(Schema(), Schema(), _WHERE)


def test_a_retyped_column_names_both_types() raises:
    var names: List[String] = ["id", "region", "cents"]
    var types: List[ArrowType] = [
        ArrowType.INT64,
        ArrowType.INT64,
        ArrowType.FLOAT64,
    ]
    assert_equal(
        _error(_orders(), _schema(names, types)),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=region: the reader learned string and the database now has"
        " int64",
    )


def test_a_dropped_column_is_no_longer_there() raises:
    var names: List[String] = ["id", "cents"]
    var types: List[ArrowType] = [ArrowType.INT64, ArrowType.FLOAT64]
    assert_equal(
        _error(_orders(), _schema(names, types)),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=region: the column is no longer there",
    )


def test_an_added_column_is_new() raises:
    var names: List[String] = ["id", "region", "cents", "note"]
    var types: List[ArrowType] = [
        ArrowType.INT64,
        ArrowType.STRING,
        ArrowType.FLOAT64,
        ArrowType.STRING,
    ]
    assert_equal(
        _error(_orders(), _schema(names, types)),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=note: the column is new",
    )


def test_an_empty_learned_schema_names_the_first_column_as_new() raises:
    assert_equal(
        _error(Schema(), _orders()),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=id: the column is new",
    )


def test_a_table_with_no_columns_now_drops_the_first_learned_one() raises:
    assert_equal(
        _error(_orders(), Schema()),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=id: the column is no longer there",
    )


def test_the_first_difference_in_learned_order_is_the_one_named() raises:
    """`id` is retyped and `cents` is dropped: the retyped `id` comes first."""
    var names: List[String] = ["id", "region"]
    var types: List[ArrowType] = [ArrowType.STRING, ArrowType.STRING]
    assert_equal(
        _error(_orders(), _schema(names, types)),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=id: the reader learned int64 and the database now has string",
    )


def test_a_learned_difference_is_named_before_a_new_column() raises:
    var names: List[String] = ["extra", "id", "cents"]
    var types: List[ArrowType] = [
        ArrowType.INT64,
        ArrowType.INT64,
        ArrowType.FLOAT64,
    ]
    assert_equal(
        _error(_orders(), _schema(names, types)),
        "DATABASE_SCHEMA_CHANGED: read sqlite:/data/shop.db table=orders"
        " column=region: the column is no longer there",
    )


def test_a_reordered_table_is_unchanged() raises:
    var names: List[String] = ["cents", "id", "region"]
    var types: List[ArrowType] = [
        ArrowType.FLOAT64,
        ArrowType.INT64,
        ArrowType.STRING,
    ]
    check_schema_unchanged(_orders(), _schema(names, types), _WHERE)


def test_nullability_is_not_compared() raises:
    var b = SchemaBuilder()
    b.add_field(Field("id", ArrowType.INT64, False))
    b.add_field(Field("region", ArrowType.STRING, False))
    b.add_field(Field("cents", ArrowType.FLOAT64, False))
    check_schema_unchanged(_orders(), b.build(), _WHERE)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
