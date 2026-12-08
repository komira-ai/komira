# =============================================================================
# test_physical_plan_arrow_ipc_spec: the SOURCE_ARROW_IPC arm of SourceSpecPod
# =============================================================================
#
#   * test_the_arrow_ipc_arm_carries_its_path_and_schema:
#     `SourceSpecPod.arrow_ipc` keeps the path and every field of the schema,
#     in order, with its type, nullability and (for a timestamp) timezone, and
#     leaves every other arm at its default (no Parquet path, not total, no
#     dependency, no batch handle, no JSONL path), so a consumer keyed on
#     another kind reads nothing from it.
#   * test_an_empty_spec_reads_no_arrow_ipc_file: the default spec names no
#     Arrow IPC path and holds a schema of no column.
#   * test_the_kind_is_new_and_the_version_moved: SOURCE_ARROW_IPC is a value
#     no other source kind has, and the IR version has moved on from 22,
#     the version that added it (the current version is 23).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from physical_plan.physical_plan import (
    PHYSICAL_PLAN_IR_VERSION,
    SOURCE_ARROW_IPC,
    SOURCE_AVRO,
    SOURCE_BATCH,
    SOURCE_CONCAT,
    SOURCE_CSV,
    SOURCE_ICEBERG,
    SOURCE_JSONL,
    SOURCE_PARQUET,
    SOURCE_SINK_OUTPUT,
    SOURCE_UDF_STEP,
    SourceSpecPod,
)


def test_the_arrow_ipc_arm_carries_its_path_and_schema() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("s", ArrowType.STRING, True))
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(
        Field.timestamp("ts", ArrowType.TIMESTAMP_NS, String("UTC"), True)
    )
    var spec = SourceSpecPod.arrow_ipc(String("data/rows.arrow"), sb.build())
    assert_equal(spec.arrow_ipc_path, "data/rows.arrow")
    assert_equal(spec.arrow_ipc_schema.num_columns(), 3)
    assert_equal(spec.arrow_ipc_schema.field_name(0), "s")
    assert_equal(spec.arrow_ipc_schema.field_name(1), "id")
    assert_equal(spec.arrow_ipc_schema.field_name(2), "ts")
    assert_true(spec.arrow_ipc_schema.field_arrow_type(0) == ArrowType.STRING)
    assert_true(spec.arrow_ipc_schema.field_arrow_type(1) == ArrowType.INT64)
    assert_true(
        spec.arrow_ipc_schema.field_arrow_type(2) == ArrowType.TIMESTAMP_NS
    )
    assert_equal(spec.arrow_ipc_schema.field_tz(2), "UTC")
    assert_true(spec.arrow_ipc_schema.field_nullable(0))
    assert_false(spec.arrow_ipc_schema.field_nullable(1))
    assert_equal(spec.jsonl_path, "")
    assert_equal(spec.jsonl_schema.num_columns(), 0)
    assert_equal(spec.parquet_path, "")
    assert_false(spec.parquet_spec_is_total)
    assert_false(Bool(spec.parquet_projection))
    assert_false(Bool(spec.parquet_filter))
    assert_equal(len(spec.dep_seg_ids), 0)
    assert_equal(spec.batch_handle_id, -1)


def test_an_empty_spec_reads_no_arrow_ipc_file() raises:
    var spec = SourceSpecPod()
    assert_equal(spec.arrow_ipc_path, "")
    assert_equal(spec.arrow_ipc_schema.num_columns(), 0)


def test_the_kind_is_new_and_the_version_moved() raises:
    var others = List[UInt8]()
    others.append(SOURCE_PARQUET)
    others.append(SOURCE_BATCH)
    others.append(SOURCE_SINK_OUTPUT)
    others.append(SOURCE_CONCAT)
    others.append(SOURCE_CSV)
    others.append(SOURCE_UDF_STEP)
    others.append(SOURCE_ICEBERG)
    others.append(SOURCE_JSONL)
    others.append(SOURCE_AVRO)
    for i in range(len(others)):
        assert_true(others[i] != SOURCE_ARROW_IPC)
    assert_equal(Int(SOURCE_ARROW_IPC), 8)
    assert_equal(PHYSICAL_PLAN_IR_VERSION, 23)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
