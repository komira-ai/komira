# =============================================================================
# libkomira runs a write: a plan whose write target carries partition columns writes
# the Hive-partitioned tree COPY ... (PARTITION_BY (...)) writes
# =============================================================================
#
# Each plan is bound from SQL in this process, encoded as a `WirePlanEnvelope`
# with a `WriteTarget` that carries `partition_by`
# (`plan_to_bytes_with_write_target`) and run by the published libkomira
# (`komira_plan_stream`). The input is the SQL partition test's
# (test_run_sql_copy_partitioned.mojo): sales.csv with five rows over three
# (year, month) pairs and two regions, written under the test's scratch
# directory. That the plan and SQL COPY write the same bytes is sdk_exec's
# test_run_plan.
#
# What each test proves:
#   * test_a_plan_writes_the_year_and_month_tree: PARTITION_BY (year, month)
#     by plan writes `year=<y>/month=<m>/data_0.parquet` for each pair, the
#     layout the SQL test expects; `Count` is every row; the tree read back
#     with `hive_partitioning = true` holds the rows of the query, and one
#     file read alone holds only the columns that are not partition columns.
#   * test_a_write_without_partition_columns_is_one_file: a target with no
#     partition columns declares version 5, as every write envelope did
#     before the field, and still writes one file at its path.
#   * test_an_empty_result_makes_an_empty_directory: no row makes the target
#     directory with nothing in it, and answers 0.
#   * test_a_missing_partition_column_is_refused_by_name: an envelope whose
#     partition column is not a column of the plan's output is refused when
#     the library decodes it with PLAN_WIRE_PARTITION_COLUMN_MISSING and its
#     whole message,
#     and nothing is made at the target.
#   * test_a_refused_target_touches_nothing: a target directory holding a
#     file, a target that is a file and a missing parent directory are
#     refused at `bind`, a FLOAT partition column at `execute`, each with the
#     message the SQL door gives, and no file or directory is made or
#     changed.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.

from std.os import listdir, makedirs
from std.os.path import exists, isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch
from arrow.table import Table
from arrow.write_target import (
    WCOMP_SNAPPY,
    WFMT_PARQUET,
    WriteTarget,
)
from komira_plan_harness import CanonPolicy, render_batch
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_BIND,
    REFUSED_AT_DECODE,
    REFUSED_AT_EXECUTE,
    Check,
    require_each_fails,
)
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from plan_proto.plan import WireWriteTarget, WirePlanEnvelope
from plan_proto.plan_vocabulary import WriteCompression, WriteFormat
from plan_wire import (
    PLAN_WIRE_PARTITION_COLUMN_MISSING,
    PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION,
    plan_envelope_from_bytes,
    plan_to_bytes,
    plan_to_bytes_with_write_target,
    plan_wire_envelope_prescan,
)
from proto_codec import decode_proto, encode_proto
from runtime_paths import test_tmpdir

comptime _SALES = (
    "id,amount,year,month,region\n"
    "1,120,2027,1,east\n"
    "2,40,2027,2,west\n"
    "3,75,2028,1,east\n"
    "4,200,2027,1,west\n"
    "5,10,2028,1,east\n"
)


def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/plan_write_partitioned_" + name
    makedirs(d, exist_ok=True)
    with open(d + "/sales.csv", "w") as f:
        f.write(_SALES)
    return d^


def _sales(d: String) -> String:
    return "read_csv('" + d + "/sales.csv')"


def _tree(root: String, prefix: String, mut out: List[String]) raises:
    var names = listdir(root)
    for i in range(len(names)):
        var path = root + "/" + names[i]
        if isdir(path):
            _tree(path, prefix + names[i] + "/", out)
        else:
            out.append(prefix + names[i])


def _files(root: String) raises -> String:
    """Every file under `root`, relative to it, sorted, one per line."""
    var out = List[String]()
    _tree(root, String(""), out)
    sort(out)
    var s = String("")
    for i in range(len(out)):
        s += out[i] + "\n"
    return s^


def _envelope(
    door: SqlDoor, sql: String, target: WriteTarget
) raises -> List[UInt8]:
    """The write envelope of `sql` to `target`."""
    return plan_to_bytes_with_write_target(door.bind(sql), target)


def _count(var table: Table) raises -> Int:
    var batch = only_batch(table^)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    return Int(batch.column_at(0).as_primitive[DType.int64]().get(0))


def _ok(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    return only_batch(door.run(door.bind(sql)))


def _rows(mut door: SqlDoor, sql: String) raises -> String:
    """The rows of `sql`'s answer in the canonical text, one per line."""
    var text = render_batch(_ok(door, sql), CanonPolicy())
    var out = String("")
    for r in range(text.num_rows()):
        out += text.row_text(r) + "\n"
    return out^


def _refused(
    mut door: SqlDoor, envelope: List[UInt8], step: Int, message: String
) raises:
    var refusal = door.door.refusal(envelope)
    assert_equal(refusal.step, step, refusal.message)
    assert_equal(refusal.message, message)


def _a_plan_writes_the_year_and_month_tree(library: Int) raises:
    var door = open_sql_door(library)
    var d = _dir("tree")
    var out = d + "/out"
    var bytes = _envelope(
        door,
        "SELECT id, amount, year, month FROM " + _sales(d),
        WriteTarget(
            out, WFMT_PARQUET, WCOMP_SNAPPY, [String("year"), String("month")]
        ),
    )
    assert_equal(
        Int(plan_wire_envelope_prescan(bytes).version),
        Int(PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION),
    )
    assert_equal(_count(door.door.run(bytes)), 5)
    assert_equal(
        _files(out),
        "year=2027/month=1/data_0.parquet\n"
        "year=2027/month=2/data_0.parquet\n"
        "year=2028/month=1/data_0.parquet\n",
    )
    assert_equal(
        _rows(
            door,
            "SELECT id, amount, year, month FROM read_parquet('" + out
            + "/**/*.parquet', hive_partitioning = true) ORDER BY id",
        ),
        _rows(door, "SELECT id, amount, year, month FROM " + _sales(d) + " ORDER BY id"),
    )
    var back = _ok(
        door,
        "SELECT * FROM read_parquet('" + out + "/**/*.parquet', hive_partitioning = true)",
    )
    assert_equal(back.num_columns(), 4)
    assert_equal(back.schema.field_name(2), "month")
    assert_equal(back.schema.field_name(3), "year")
    assert_true(back.schema.field_arrow_type(3) == ArrowType.INT64)
    assert_equal(
        _rows(
            door,
            "SELECT * FROM read_parquet('" + out
            + "/year=2027/month=1/data_0.parquet', hive_partitioning = false)"
            " ORDER BY id",
        ),
        _rows(
            door,
            "SELECT id, amount FROM " + _sales(d)
            + " WHERE year = 2027 AND month = 1 ORDER BY id",
        ),
    )


def _a_write_without_partition_columns_is_one_file(library: Int) raises:
    var door = open_sql_door(library)
    var d = _dir("one_file")
    var bytes = _envelope(
        door,
        "SELECT id, year FROM " + _sales(d),
        WriteTarget(d + "/out.parquet", WFMT_PARQUET, WCOMP_SNAPPY),
    )
    assert_equal(Int(plan_wire_envelope_prescan(bytes).version), 5)
    var decoded = plan_envelope_from_bytes(bytes.copy())
    assert_equal(len(decoded.write_target.value().partition_by), 0)
    assert_equal(_count(door.door.run(bytes)), 5)
    assert_false(isdir(d + "/out.parquet"))
    assert_equal(
        _rows(door, "SELECT id, year FROM read_parquet('" + d + "/out.parquet') ORDER BY id"),
        _rows(door, "SELECT id, year FROM " + _sales(d) + " ORDER BY id"),
    )


def _an_empty_result_makes_an_empty_directory(library: Int) raises:
    var door = open_sql_door(library)
    var d = _dir("empty")
    var bytes = _envelope(
        door,
        "SELECT id, year FROM " + _sales(d) + " WHERE id < 0",
        WriteTarget(d + "/out", WFMT_PARQUET, WCOMP_SNAPPY, [String("year")]),
    )
    assert_equal(_count(door.door.run(bytes)), 0)
    assert_true(isdir(d + "/out"))
    assert_equal(len(listdir(d + "/out")), 0)


def _a_missing_partition_column_is_refused_by_name(library: Int) raises:
    var door = open_sql_door(library)
    var d = _dir("missing")
    var out = d + "/out"
    # The encoder refuses the column too, so the envelope is the plain one
    # with a target added: version 7, partitioned by `day`.
    var plan = door.bind("SELECT id, amount, year FROM " + _sales(d))
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(plan))
    env.format_version = PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION
    # Wire numbers are engine codes + 1: parquet 1, snappy 1.
    env.write_target = Optional(
        WireWriteTarget(
            WriteFormat(1), WriteCompression(1), [String("day")], None, 1, Optional(out), None
        )
    )
    _refused(
        door,
        encode_proto[WirePlanEnvelope](env),
        REFUSED_AT_DECODE,
        String("decode: ") + PLAN_WIRE_PARTITION_COLUMN_MISSING + ": '" + out
        + "' (FORMAT 'parquet', COMPRESSION 'snappy', PARTITION_BY (day)):"
        " the partition column 'day' is not a column of the plan's output"
        " (id, amount, year)",
    )
    assert_false(exists(out))


def _a_refused_target_touches_nothing(library: Int) raises:
    var door = open_sql_door(library)
    var d = _dir("refused")
    var query = "SELECT id, amount, year FROM " + _sales(d)
    var by_year: List[String] = [String("year")]
    makedirs(d + "/full", exist_ok=True)
    with open(d + "/full/old.txt", "w") as f:
        f.write("old")
    _refused(
        door,
        _envelope(door, query, WriteTarget(d + "/full", WFMT_PARQUET, WCOMP_SNAPPY, by_year.copy())),
        REFUSED_AT_BIND,
        "bind: COPY_TARGET_EXISTS: COPY ... TO '" + d + "/full' (PARTITION_BY"
        " (year)): the directory is not empty; OVERWRITE, OVERWRITE_OR_IGNORE and"
        " APPEND are not supported",
    )
    assert_equal(_files(d + "/full"), "old.txt\n")
    _refused(
        door,
        _envelope(door, query, WriteTarget(d + "/sales.csv", WFMT_PARQUET, WCOMP_SNAPPY, by_year.copy())),
        REFUSED_AT_BIND,
        "bind: COPY_TARGET_EXISTS: COPY ... TO '" + d + "/sales.csv'"
        " (PARTITION_BY (year)): it is a file, not a directory; OVERWRITE is not"
        " supported",
    )
    _refused(
        door,
        _envelope(door, query, WriteTarget(d + "/no/out", WFMT_PARQUET, WCOMP_SNAPPY, by_year.copy())),
        REFUSED_AT_BIND,
        "bind: STORAGE_NOT_FOUND: COPY ... TO '" + d + "/no/out' (PARTITION_BY"
        " (year)): the directory '" + d + "/no' does not exist",
    )
    _refused(
        door,
        _envelope(
            door,
            "SELECT id, year, CAST(amount AS DOUBLE) AS f FROM " + _sales(d),
            WriteTarget(
                d + "/out", WFMT_PARQUET, WCOMP_SNAPPY, [String("year"), String("f")]
            ),
        ),
        REFUSED_AT_EXECUTE,
        "execute: COPY_TYPE_UNSUPPORTED: COPY ... TO '" + d + "/out' (PARTITION_BY"
        " (year, f)): column 'f' has type " + String(ArrowType.FLOAT64)
        + ", which is not written as a partition directory name yet",
    )
    assert_false(exists(d + "/out"))
    assert_false(exists(d + "/no"))


def test_a_plan_writes_the_year_and_month_tree() raises:
    _a_plan_writes_the_year_and_month_tree(LIBKOMIRA)


def test_a_write_without_partition_columns_is_one_file() raises:
    _a_write_without_partition_columns_is_one_file(LIBKOMIRA)


def test_an_empty_result_makes_an_empty_directory() raises:
    _an_empty_result_makes_an_empty_directory(LIBKOMIRA)


def test_a_missing_partition_column_is_refused_by_name() raises:
    _a_missing_partition_column_is_refused_by_name(LIBKOMIRA)


def test_a_refused_target_touches_nothing() raises:
    _a_refused_target_touches_nothing(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_plan_writes_the_year_and_month_tree")
    checks.append(_a_plan_writes_the_year_and_month_tree)
    names.append("a_write_without_partition_columns_is_one_file")
    checks.append(_a_write_without_partition_columns_is_one_file)
    names.append("an_empty_result_makes_an_empty_directory")
    checks.append(_an_empty_result_makes_an_empty_directory)
    names.append("a_missing_partition_column_is_refused_by_name")
    checks.append(_a_missing_partition_column_is_refused_by_name)
    names.append("a_refused_target_touches_nothing")
    checks.append(_a_refused_target_touches_nothing)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
