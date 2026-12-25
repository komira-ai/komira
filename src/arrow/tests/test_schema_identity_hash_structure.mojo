# =============================================================================
# schema_identity_hash: the structural identity of a Schema.
#
# Holds: the empty schema and a one-column schema hash to pinned values (the
# hash is a plan-cache key input); schemas with the same (name, type, nullable,
# decimal) sequence hash equal however they were built; a change of column
# order, name, type, nullability, decimal precision or decimal scale, or an
# extra column, changes the hash; field metadata does not.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_not_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.schema_identity import schema_identity_hash


def _one(name: String, t: ArrowType, nullable: Bool) -> Schema:
    return Schema.from_fields_1(Field(name, t, nullable))


def test_empty_schema_hash_is_the_pinned_value() raises:
    var sb = SchemaBuilder()
    var s = sb.build()
    assert_equal(schema_identity_hash(s), UInt64(7091609647249958228))


def test_one_int64_column_hash_is_the_pinned_value() raises:
    var s = _one("a", ArrowType.INT64, True)
    assert_equal(schema_identity_hash(s), UInt64(10383799396840056988))


def test_same_fields_built_two_ways_hash_equal() raises:
    var a = Schema.from_fields_2(
        Field("x", ArrowType.INT32, False), Field("y", ArrowType.STRING, True)
    )
    var sb = SchemaBuilder()
    sb.add_field(Field("x", ArrowType.INT32, False))
    sb.add_field(Field("y", ArrowType.STRING, True))
    var b = sb.build()
    assert_equal(schema_identity_hash(a), schema_identity_hash(b))


def test_column_order_changes_the_hash() raises:
    var a = Schema.from_fields_2(
        Field("x", ArrowType.INT32, False), Field("y", ArrowType.STRING, True)
    )
    var b = Schema.from_fields_2(
        Field("y", ArrowType.STRING, True), Field("x", ArrowType.INT32, False)
    )
    assert_not_equal(schema_identity_hash(a), schema_identity_hash(b))


def test_name_type_and_nullable_each_change_the_hash() raises:
    var base = schema_identity_hash(_one("a", ArrowType.INT64, True))
    assert_not_equal(
        base, schema_identity_hash(_one("b", ArrowType.INT64, True))
    )
    assert_not_equal(
        base, schema_identity_hash(_one("a", ArrowType.INT32, True))
    )
    assert_not_equal(
        base, schema_identity_hash(_one("a", ArrowType.INT64, False))
    )


def test_extra_column_changes_the_hash() raises:
    var one = _one("a", ArrowType.INT64, True)
    var two = Schema.from_fields_2(
        Field("a", ArrowType.INT64, True), Field("b", ArrowType.INT64, True)
    )
    assert_not_equal(schema_identity_hash(one), schema_identity_hash(two))


def test_decimal_precision_and_scale_change_the_hash() raises:
    var d_10_2 = Schema.from_fields_1(Field.decimal128("d", 10, 2, True))
    var d_10_4 = Schema.from_fields_1(Field.decimal128("d", 10, 4, True))
    var d_12_2 = Schema.from_fields_1(Field.decimal128("d", 12, 2, True))
    var d_10_2_again = Schema.from_fields_1(Field.decimal128("d", 10, 2, True))
    assert_not_equal(schema_identity_hash(d_10_2), schema_identity_hash(d_10_4))
    assert_not_equal(schema_identity_hash(d_10_2), schema_identity_hash(d_12_2))
    assert_equal(
        schema_identity_hash(d_10_2), schema_identity_hash(d_10_2_again)
    )


def test_field_metadata_does_not_change_the_hash() raises:
    var plain = Field("a", ArrowType.INT64, True)
    var tagged = Field("a", ArrowType.INT64, True)
    tagged.set_metadata("origin", "writer-7")
    assert_equal(
        schema_identity_hash(Schema.from_fields_1(plain)),
        schema_identity_hash(Schema.from_fields_1(tagged)),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
