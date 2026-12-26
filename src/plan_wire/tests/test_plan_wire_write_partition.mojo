# =============================================================================
# WireWriteTarget.partition_by: the partition columns of a write on the wire
# =============================================================================
#
# The plan is a scan of `sales.parquet` (id, amount, year, month); nothing is
# read or written, only encoded and decoded. Bytes the encoder refuses to write
# (an understated version, a column the plan does not have) are built by hand
# from the field numbers in plan.proto.
#
# What each test proves:
#   * test_partition_columns_round_trip: a target with partition columns
#     (year, month) decodes to the same path, format, codec and columns in the
#     same order, beside the same plan.
#   * test_the_version_follows_the_target: a plain plan declares 4, a write to
#     one file 5 and a write with partition columns 7, and the bytes of a write
#     without partition columns are the bytes of the same target encoded with
#     an empty list.
#   * test_a_reader_of_versions_4_to_6_refuses_a_partitioned_envelope: a
#     reader that speaks only {4, 5, 6} (the set before this field) refuses the
#     version-7 envelope by name before it parses the plan, and still admits
#     the version-5 write of the same plan.
#   * test_a_version_5_envelope_without_the_field_is_one_file: hand-built
#     version-5 bytes with a target of fields 1 to 3 only, the shape every
#     earlier producer wrote, decode to a target with no partition columns.
#   * test_partition_columns_under_versions_5_and_6_are_refused: field 5
#     present under version 5, and under version 6 (the version of a scan with
#     a credential name), is PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED with
#     its whole message, and version 7 with the same target is admitted.
#   * test_a_missing_partition_column_is_refused_by_name: a column the plan's
#     output does not have is PLAN_WIRE_PARTITION_COLUMN_MISSING with its whole
#     message, on decode and on encode; a name in another case is missing too,
#     since names are compared exactly.
#   * test_unwritable_partition_lists_are_refused: a name given twice, a list
#     naming every output column, and partition columns with JSON are
#     PLAN_WIRE_UNSUPPORTED_WRITE_TARGET with their whole messages, on decode
#     and on encode; CSV is accepted.
#   * test_a_partitioned_write_over_a_credentialed_scan_declares_7: a write
#     with partition columns over a scan that carries a credential name (which
#     alone declares 6) declares 7, the higher floor, and decodes with both the
#     credential and the columns; the same bytes declaring 6 are
#     PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED with the whole message, since
#     meeting the access floor does not meet the partition floor.
#   * test_plan_from_bytes_names_the_partition_columns_it_refuses: the decoder
#     that cannot carry a destination refuses a partitioned write by
#     PLAN_WIRE_WRITE_TARGET_DROPPED, naming the partition columns.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_JSONL,
    WFMT_PARQUET,
    WriteTarget,
)
from plan_ir.logical_plan import LogicalPlan
from scan_source.parquet_source import ParquetSource
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams
from scan_source.source_variant import SourceVariant, SOURCE_VARIANT_BINDING
from plan_wire import (
    PLAN_WIRE_ACCESS_MIN_VERSION,
    PLAN_WIRE_FORMAT_VERSION,
    PLAN_WIRE_PARTITION_COLUMN_MISSING,
    PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION,
    PLAN_WIRE_UNSUPPORTED_WRITE_TARGET,
    PLAN_WIRE_VERSION_MISMATCH,
    PLAN_WIRE_WRITE_TARGET_DROPPED,
    PLAN_WIRE_WRITE_TARGET_MIN_VERSION,
    PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED,
    PlanWireVersionSet,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes,
    plan_to_bytes_with_write_target,
    plan_wire_admit,
    plan_wire_envelope_prescan,
)
from plan_proto.plan import WirePlan, WirePlanEnvelope
from proto_codec import decode_proto, encode_proto


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("amount", ArrowType.INT64, True))
    sb.add_field(Field("year", ArrowType.INT64, False))
    sb.add_field(Field("month", ArrowType.INT64, False))
    return sb.build()


def _plan() raises -> LogicalPlan:
    return LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource("sales.parquet", _schema())), _schema()
    )


def _credentialed_plan(credential: String) raises -> LogicalPlan:
    """A database scan of the same four columns whose binding carries the
    name of a credential: alone, such a plan declares version 6."""
    var params = ScanParams()
    params.put_str(String("host"), String("db.example.test"))
    var binding = ScanBinding(
        kind_id=scan_kind_id(String("komira.postgres.table")),
        kind_name=String("komira.postgres.table"),
        name=String("postgres://db.example.test:5432/app table=public.sales"),
        params=params^,
        schema=_schema(),
        fingerprint=UInt64(0x5A1E),
        structural_id=UInt64(0x5A1E),
        gate=PushdownGate.reject_all(),
        credential=credential.copy(),
    )
    return LogicalPlan.scan_from_source(
        SourceVariant(tag=SOURCE_VARIANT_BINDING, binding=binding^), _schema()
    )


def _target(var columns: List[String]) -> WriteTarget:
    return WriteTarget("out", WFMT_PARQUET, WCOMP_SNAPPY, columns^)


# ---- hand-built bytes, from plan.proto's field numbers ----------------------


def _varint(mut out: List[UInt8], var v: UInt64):
    while v >= 0x80:
        out.append(UInt8(v & 0x7F) | 0x80)
        v >>= 7
    out.append(UInt8(v))


def _len_field(mut out: List[UInt8], field: Int, payload: List[UInt8]):
    _varint(out, UInt64(field << 3 | 2))
    _varint(out, UInt64(len(payload)))
    out.extend(payload.copy())


def _str_field(mut out: List[UInt8], field: Int, s: String):
    var payload = List[UInt8]()
    for b in s.as_bytes():
        payload.append(b)
    _len_field(out, field, payload)


def _varint_field(mut out: List[UInt8], field: Int, v: UInt64):
    _varint(out, UInt64(field << 3))
    _varint(out, v)


def _wire_target(
    path: String, fmt_wire: UInt64, codec_wire: UInt64, columns: List[String]
) -> List[UInt8]:
    """`WireWriteTarget`: path 1, format 2, codec 3 (wire numbers are engine
    codes + 1), and one field 5 per partition column."""
    var out = List[UInt8]()
    _str_field(out, 1, path)
    _varint_field(out, 2, fmt_wire)
    _varint_field(out, 3, codec_wire)
    for i in range(len(columns)):
        _str_field(out, 5, columns[i])
    return out^


def _envelope(version: UInt32, target: List[UInt8]) raises -> List[UInt8]:
    """`WirePlanEnvelope`: format_version 1, the plan 2, the target 3."""
    var plain = decode_proto[WirePlanEnvelope](plan_to_bytes(_plan()))
    var out = List[UInt8]()
    _varint_field(out, 1, UInt64(version))
    _len_field(out, 2, encode_proto[WirePlan](plain.plan.value()))
    _len_field(out, 3, target)
    return out^


def _decode_error(var bytes: List[UInt8]) -> String:
    try:
        _ = plan_envelope_from_bytes(bytes^)
    except e:
        return String(e)
    return String("decoded")


def _encode_error(target: WriteTarget) -> String:
    try:
        _ = plan_to_bytes_with_write_target(_plan(), target)
    except e:
        return String(e)
    return String("encoded")


def _strs(got: List[String]) -> String:
    var s = String("")
    for i in range(len(got)):
        if i > 0:
            s += " "
        s += got[i]
    return s^


# ---- the tests -----------------------------------------------------------------


def test_partition_columns_round_trip() raises:
    var wire = plan_to_bytes_with_write_target(
        _plan(), _target([String("year"), String("month")])
    )
    var back = plan_envelope_from_bytes(wire^)
    ref t = back.write_target.value()
    assert_equal(t.path, "out")
    assert_equal(Int(t.fmt), Int(WFMT_PARQUET))
    assert_equal(Int(t.codec), Int(WCOMP_SNAPPY))
    assert_equal(_strs(t.partition_by), "year month")
    assert_equal(back.take_plan().structural_hash(), _plan().structural_hash())


def test_the_version_follows_the_target() raises:
    assert_equal(
        Int(plan_wire_envelope_prescan(plan_to_bytes(_plan())).version),
        Int(PLAN_WIRE_FORMAT_VERSION),
    )
    var one_file = plan_to_bytes_with_write_target(
        _plan(), WriteTarget("out.parquet", WFMT_PARQUET, WCOMP_SNAPPY)
    )
    assert_equal(
        Int(plan_wire_envelope_prescan(one_file).version),
        Int(PLAN_WIRE_WRITE_TARGET_MIN_VERSION),
    )
    var empty_list = plan_to_bytes_with_write_target(
        _plan(),
        WriteTarget("out.parquet", WFMT_PARQUET, WCOMP_SNAPPY, List[String]()),
    )
    assert_true(one_file == empty_list, "an empty partition list changed the bytes")
    var tree = plan_to_bytes_with_write_target(_plan(), _target([String("year")]))
    assert_equal(
        Int(plan_wire_envelope_prescan(tree).version),
        Int(PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION),
    )
    assert_equal(Int(PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION), 7)


def test_a_reader_of_versions_4_to_6_refuses_a_partitioned_envelope() raises:
    var earlier = (
        PlanWireVersionSet.only(PLAN_WIRE_FORMAT_VERSION)
        .plus(PLAN_WIRE_WRITE_TARGET_MIN_VERSION)
        .plus(PLAN_WIRE_ACCESS_MIN_VERSION)
    )
    var tree = plan_to_bytes_with_write_target(_plan(), _target([String("year")]))
    var refusal = String("")
    try:
        plan_wire_admit(tree, earlier)
    except e:
        refusal = String(e)
    assert_true(
        refusal.startswith(
            PLAN_WIRE_VERSION_MISMATCH + ": these bytes declare format_version=7;"
        ),
        "a {4, 5, 6} reader did not refuse version 7 by name: " + refusal,
    )
    plan_wire_admit(
        plan_to_bytes_with_write_target(
            _plan(), WriteTarget("out.parquet", WFMT_PARQUET, WCOMP_SNAPPY)
        ),
        earlier,
    )


def test_a_version_5_envelope_without_the_field_is_one_file() raises:
    # parquet = 0 + 1, uncompressed = 1 + 1.
    var old = _envelope(5, _wire_target("out.parquet", 1, 2, List[String]()))
    var back = plan_envelope_from_bytes(old^)
    ref t = back.write_target.value()
    assert_equal(t.path, "out.parquet")
    assert_equal(Int(t.fmt), Int(WFMT_PARQUET))
    assert_equal(Int(t.codec), Int(WCOMP_UNCOMPRESSED))
    assert_equal(len(t.partition_by), 0)


def test_partition_columns_under_versions_5_and_6_are_refused() raises:
    var target = _wire_target("out", 1, 1, [String("year")])
    for v in range(5, 7):
        assert_equal(
            _decode_error(_envelope(UInt32(v), target)),
            String(PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED)
            + ": these bytes carry `WireWriteTarget.partition_by` (field 5) and"
            " declare format_version="
            + String(v)
            + ", but a write with partition columns MUST declare at least 7: a"
            " reader of an earlier version skips the field and writes one file"
            " where a partitioned directory was asked for. Set format_version=7"
            " on the envelope.",
        )
    var back = plan_envelope_from_bytes(_envelope(7, target))
    assert_equal(_strs(back.write_target.value().partition_by), "year")


def test_a_partitioned_write_over_a_credentialed_scan_declares_7() raises:
    var credential = String("uri.0123456789abcdef")
    var alone = plan_to_bytes(_credentialed_plan(credential))
    assert_equal(
        Int(plan_wire_envelope_prescan(alone).version), Int(PLAN_WIRE_ACCESS_MIN_VERSION)
    )
    var bytes = plan_to_bytes_with_write_target(
        _credentialed_plan(credential), _target([String("year")])
    )
    assert_equal(Int(plan_wire_envelope_prescan(bytes).version), 7)
    var back = plan_envelope_from_bytes(bytes.copy())
    assert_equal(_strs(back.write_target.value().partition_by), "year")
    var plan = back.take_plan()
    assert_equal(
        String(plan.scan_data_ref().source.binding_ref().credential), credential
    )
    # The encoder writes field 1 first as a one-byte varint: byte 1 is the
    # version.
    assert_true(
        bytes[0] == UInt8(0x08) and bytes[1] == UInt8(7),
        "the envelope no longer starts with a one-byte format_version varint",
    )
    bytes[1] = UInt8(6)
    assert_equal(
        _decode_error(bytes^),
        String(PLAN_WIRE_WRITE_TARGET_VERSION_UNDERSTATED)
        + ": these bytes carry `WireWriteTarget.partition_by` (field 5) and"
        " declare format_version=6, but a write with partition columns MUST"
        " declare at least 7: a reader of an earlier version skips the field"
        " and writes one file where a partitioned directory was asked for. Set"
        " format_version=7 on the envelope.",
    )


def test_a_missing_partition_column_is_refused_by_name() raises:
    var want = (
        String(PLAN_WIRE_PARTITION_COLUMN_MISSING)
        + ": 'out' (FORMAT 'parquet', COMPRESSION 'snappy', PARTITION_BY"
        " (year, day)): the partition column 'day' is not a column of the"
        " plan's output (id, amount, year, month)"
    )
    assert_equal(
        _decode_error(
            _envelope(7, _wire_target("out", 1, 1, [String("year"), String("day")]))
        ),
        want,
    )
    assert_equal(_encode_error(_target([String("year"), String("day")])), want)
    assert_equal(
        _encode_error(_target([String("Year")])),
        String(PLAN_WIRE_PARTITION_COLUMN_MISSING)
        + ": 'out' (FORMAT 'parquet', COMPRESSION 'snappy', PARTITION_BY"
        " (Year)): the partition column 'Year' is not a column of the plan's"
        " output (id, amount, year, month)",
    )


def test_unwritable_partition_lists_are_refused() raises:
    var twice = (
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out' (FORMAT 'parquet', COMPRESSION 'snappy', PARTITION_BY"
        " (year, month, year)): the partition column 'year' is named twice"
    )
    var twice_cols: List[String] = [String("year"), String("month"), String("year")]
    assert_equal(_decode_error(_envelope(7, _wire_target("out", 1, 1, twice_cols))), twice)
    assert_equal(_encode_error(_target(twice_cols.copy())), twice)

    var all_cols: List[String] = [String("month"), String("year"), String("amount"), String("id")]
    var every = (
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out' (FORMAT 'parquet', COMPRESSION 'snappy', PARTITION_BY"
        " (month, year, amount, id)): the partition columns name every column"
        " of the plan's output (id, amount, year, month): no column is left to"
        " write in the files"
    )
    assert_equal(_decode_error(_envelope(7, _wire_target("out", 1, 1, all_cols))), every)
    assert_equal(_encode_error(_target(all_cols.copy())), every)

    var json = (
        String(PLAN_WIRE_UNSUPPORTED_WRITE_TARGET)
        + ": 'out' (FORMAT 'json', COMPRESSION 'uncompressed', PARTITION_BY"
        " (year)): partition columns are written for FORMAT 'parquet' or"
        " 'csv', not 'json'"
    )
    # jsonl = 2 + 1, uncompressed = 1 + 1.
    assert_equal(_decode_error(_envelope(7, _wire_target("out", 3, 2, [String("year")]))), json)
    assert_equal(
        _encode_error(WriteTarget("out", WFMT_JSONL, WCOMP_UNCOMPRESSED, [String("year")])),
        json,
    )

    var csv = plan_envelope_from_bytes(
        plan_to_bytes_with_write_target(
            _plan(), WriteTarget("out", WFMT_CSV, WCOMP_GZIP, [String("month")])
        )
    )
    assert_equal(Int(csv.write_target.value().fmt), Int(WFMT_CSV))
    assert_equal(_strs(csv.write_target.value().partition_by), "month")


def test_plan_from_bytes_names_the_partition_columns_it_refuses() raises:
    var refusal = String("")
    try:
        _ = plan_from_bytes(
            plan_to_bytes_with_write_target(_plan(), _target([String("year")]))
        )
    except e:
        refusal = String(e)
    assert_true(
        refusal.startswith(
            PLAN_WIRE_WRITE_TARGET_DROPPED
            + ": these bytes carry a write target ('out' (FORMAT 'parquet',"
            " COMPRESSION 'snappy', PARTITION_BY (year)))"
        ),
        refusal,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
