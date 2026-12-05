# =============================================================================
# Behaviour tests for schema_identity_hash: equal shapes hash equal, and each
# folded property (count, name, type, nullability, decimal p/s, order) moves it.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.schema import Schema, Field, SchemaBuilder
from arrow.arrow_types import ArrowType
from arrow.schema_identity import schema_identity_hash


def _one(name: String, t: ArrowType, nullable: Bool) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, t, nullable))
    return sb.build()


def _two(a: Field, b: Field) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(a)
    sb.add_field(b)
    return sb.build()


def test_empty_schema_hash_is_nonzero_and_stable() raises:
    """The empty schema has a non-zero hash, identical on every call."""
    var h1 = schema_identity_hash(Schema())
    var empty = SchemaBuilder()
    var h2 = schema_identity_hash(empty.build())
    assert_true(h1 != UInt64(0))
    assert_true(h1 == h2)


def test_equal_shapes_hash_equal() raises:
    """Independently built schemas with the same shape hash equal."""
    var a = _one("x", ArrowType.INT64, False)
    var b = _one("x", ArrowType.INT64, False)
    assert_true(schema_identity_hash(a) == schema_identity_hash(b))
    assert_true(schema_identity_hash(a) == schema_identity_hash(a.copy()))


def test_column_count_changes_hash() raises:
    """A prefix-equal schema does not alias a longer one."""
    var short = _one("x", ArrowType.INT64, False)
    var longer = _two(
        Field("x", ArrowType.INT64, False), Field("y", ArrowType.INT64, False)
    )
    assert_true(schema_identity_hash(short) != schema_identity_hash(longer))
    assert_true(schema_identity_hash(Schema()) != schema_identity_hash(short))


def test_name_changes_hash() raises:
    """Renaming a column changes the hash."""
    var a = _one("x", ArrowType.INT64, False)
    var b = _one("y", ArrowType.INT64, False)
    assert_true(schema_identity_hash(a) != schema_identity_hash(b))


def test_type_changes_hash() raises:
    """A different Arrow type changes the hash."""
    var a = _one("x", ArrowType.INT64, False)
    var b = _one("x", ArrowType.STRING, False)
    assert_true(schema_identity_hash(a) != schema_identity_hash(b))


def test_nullable_changes_hash() raises:
    """Flipping nullability changes the hash."""
    var a = _one("x", ArrowType.INT64, False)
    var b = _one("x", ArrowType.INT64, True)
    assert_true(schema_identity_hash(a) != schema_identity_hash(b))


def test_decimal_precision_and_scale_change_hash() raises:
    """DECIMAL128 columns differing in precision or scale hash differently."""
    var a = _one("d", ArrowType.DECIMAL128, False)
    var p = SchemaBuilder()
    p.add_field(Field.decimal128("d", 10, 2, False))
    var s1 = p.build()
    var q = SchemaBuilder()
    q.add_field(Field.decimal128("d", 10, 4, False))
    var s2 = q.build()
    var r = SchemaBuilder()
    r.add_field(Field.decimal128("d", 12, 2, False))
    var s3 = r.build()
    var h1 = schema_identity_hash(s1)
    assert_true(h1 != schema_identity_hash(s2))
    assert_true(h1 != schema_identity_hash(s3))
    assert_true(schema_identity_hash(s2) != schema_identity_hash(s3))
    assert_true(h1 != schema_identity_hash(a))


def test_column_order_changes_hash() raises:
    """Reordering columns changes the hash."""
    var a = _two(
        Field("x", ArrowType.INT64, False), Field("y", ArrowType.STRING, True)
    )
    var b = _two(
        Field("y", ArrowType.STRING, True), Field("x", ArrowType.INT64, False)
    )
    assert_true(schema_identity_hash(a) != schema_identity_hash(b))


def test_metadata_does_not_change_hash() raises:
    """Field metadata is deliberately not part of the structural identity."""
    var tagged = Field("x", ArrowType.INT64, False)
    tagged.set_metadata(String("k"), String("v"))
    var a = _one("x", ArrowType.INT64, False)
    var sb = SchemaBuilder()
    sb.add_field(tagged)
    var b = sb.build()
    assert_true(schema_identity_hash(a) == schema_identity_hash(b))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
