"""LazyFrame.sink_parquet with `partition_by`, against libkomira itself, and
the plan it sends, with no library.

The input is a CSV file written under the test's scratch directory. Each
partitioned write is listed and held to a committed tree; each file of the
tree is copied to a path with no `key=value` folder and read there with
scan_parquet, so that what the file itself holds is read, and held to
committed rows; and the directory is read back whole, its folders as
columns, to the source's rows.

What it holds:
- a write target with partition columns carries them in the order given and
  makes the envelope version 7; one without them is version 5 and carries
  none;
- `partition_by=[...]` writes one directory level per column, in the list's
  order, `column=value`, one `data_0.parquet` per directory, the partition
  columns kept out of the files and each file holding its directory's rows;
  scan_parquet of the directory reads the source's rows back;
- `partition_by="<name>"` names one column, and a value holding `/` is
  escaped in its directory name (`a%2Fb`) and read back as itself;
- an empty list writes one file, as the call without it does;
- a target that is an empty directory is written into;
- what the library refuses, by stage, code and message, and writing nothing:
  a column the frame does not have (PLAN_WIRE_PARTITION_COLUMN_MISSING,
  naming it and the frame's columns), a name given twice and every column
  named (PLAN_WIRE_UNSUPPORTED_WRITE_TARGET), and a target that holds a file
  (COPY_TARGET_EXISTS, at BIND).
"""

from std.os import getenv, listdir, makedirs
from std.os.path import exists, isdir
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, col, scan_csv, scan_parquet
from komira._build import build
from komira._plan import Verb, encode, field
from komira._types import ARROW_INT64
from komira._write_target import write_target
from komira_error import KomiraError, Stage
from plan_proto.plan import WireField, WireParquetSource, WirePlanEnvelope, WireSchema, WireWriteTarget
from plan_proto.plan_vocabulary import WriteCompression, WriteFormat
from proto_codec import decode_proto


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


comptime _CSV = (
    "order_id,amount,year,month,region\n"
    + "1,120,2027,1,north\n"
    + "2,40,2027,2,south\n"
    + "3,75,2028,1,a/b\n"
    + "4,200,2027,1,south\n"
    + "5,10,2028,1,north\n"
)


def _sales(name: String) raises -> LazyFrame:
    var path = _scratch(name) + "/sales.csv"
    with open(path, "w") as f:
        f.write(_CSV)
    return scan_csv(path)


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


def _rows(frame: LazyFrame) raises -> String:
    """The rows of `frame` by order_id: its column names, then one line per
    row, each cell read as an integer or a string by its column's name."""
    var result = frame.sort("order_id").collect()
    var names = result.column_names()
    var s = String("")
    for c in range(len(names)):
        if c > 0:
            s += ","
        s += names[c]
    s += "\n"
    for r in range(result.num_rows()):
        for c in range(len(names)):
            if c > 0:
                s += ","
            if names[c] == "region":
                s += result.table().value_str(c, r)
            else:
                s += String(result.table().value_i64(c, r))
        s += "\n"
    return s^


def _file_rows(root: String, name: String) raises -> String:
    """The rows the file `name` of the tree `root` holds: the file is copied to
    a path with no `key=value` folder, where a reader takes no column from the
    path, and read there."""
    var flat = _scratch("flat") + "/" + name.replace("/", "_")
    Path(flat).write_bytes(Span(Path(root + "/" + name).read_bytes()))
    return _rows(scan_parquet(flat))


# The source's rows, as the directory of every partitioned write reads back.
comptime _SOURCE_ROWS = (
    "order_id,amount,year,month,region\n1,120,2027,1,north\n2,40,2027,2,south\n3,75,2028,1,a/b\n"
    + "4,200,2027,1,south\n5,10,2028,1,north\n"
)


def _tree_rows(root: String) raises -> String:
    """The rows of the directory `root`, its folders read as columns."""
    return _rows(scan_parquet(root).select("order_id", "amount", "year", "month", "region"))


def _source() raises -> WireParquetSource:
    """A stand-in Parquet source of the columns year, month and n; nothing
    reads it."""
    var fields = List[WireField]()
    fields.append(field("year", ARROW_INT64, 5, True))
    fields.append(field("month", ARROW_INT64, 5, True))
    fields.append(field("n", ARROW_INT64, 5, True))
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(fields^, List[String](), List[String]())
    return src^


def _sent(var target: WireWriteTarget) raises -> WirePlanEnvelope:
    return decode_proto[WirePlanEnvelope](encode(build(_source(), List[Verb]()), Optional(target^)))


def test_a_partitioned_target_is_version_7() raises:
    var by: List[String] = ["year", "month"]
    var env = _sent(write_target("/out/d", WriteFormat.WFMT_PARQUET, WriteCompression.WCOMP_ZSTD, by^))
    assert_equal(Int(env.format_version), 7)
    var t = env.write_target.value().copy()
    assert_equal(t.path.value(), "/out/d")
    assert_equal(len(t.partition_by), 2)
    assert_equal(t.partition_by[0], "year")
    assert_equal(t.partition_by[1], "month")
    var plain = _sent(write_target("/out/f.parquet", WriteFormat.WFMT_PARQUET, WriteCompression.WCOMP_ZSTD))
    assert_equal(Int(plain.format_version), 5)
    assert_equal(len(plain.write_target.value().partition_by), 0)
    # An empty list is the call without one.
    var empty = _sent(
        write_target("/out/f.parquet", WriteFormat.WFMT_PARQUET, WriteCompression.WCOMP_ZSTD, List[String]())
    )
    assert_equal(Int(empty.format_version), 5)


def test_sink_parquet_partition_by_writes_the_committed_tree() raises:
    var out = _scratch("by_month") + "/out"
    _sales("by_month_src").sink_parquet(out, partition_by=["year", "month"])
    assert_equal(
        _files(out),
        "year=2027/month=1/data_0.parquet\nyear=2027/month=2/data_0.parquet\nyear=2028/month=1/data_0.parquet\n",
    )
    assert_equal(_file_rows(out, "year=2027/month=1/data_0.parquet"), "order_id,amount,region\n1,120,north\n4,200,south\n")
    assert_equal(_file_rows(out, "year=2027/month=2/data_0.parquet"), "order_id,amount,region\n2,40,south\n")
    assert_equal(_file_rows(out, "year=2028/month=1/data_0.parquet"), "order_id,amount,region\n3,75,a/b\n5,10,north\n")
    assert_equal(_tree_rows(out), _SOURCE_ROWS)


def test_one_name_is_one_column_and_its_values_are_escaped() raises:
    var out = _scratch("by_region") + "/out"
    _sales("by_region_src").filter(col("amount") > 20).sink_parquet(out, partition_by="region", compression="snappy")
    assert_equal(
        _files(out),
        "region=a%2Fb/data_0.parquet\nregion=north/data_0.parquet\nregion=south/data_0.parquet\n",
    )
    assert_equal(_file_rows(out, "region=a%2Fb/data_0.parquet"), "order_id,amount,year,month\n3,75,2028,1\n")
    assert_equal(_file_rows(out, "region=north/data_0.parquet"), "order_id,amount,year,month\n1,120,2027,1\n")
    assert_equal(
        _file_rows(out, "region=south/data_0.parquet"), "order_id,amount,year,month\n2,40,2027,2\n4,200,2027,1\n"
    )
    # Read back, `a%2Fb` is the value `a/b` again.
    assert_equal(
        _tree_rows(out),
        "order_id,amount,year,month,region\n1,120,2027,1,north\n2,40,2027,2,south\n3,75,2028,1,a/b\n"
        + "4,200,2027,1,south\n",
    )


def test_an_empty_list_writes_one_file() raises:
    var dir = _scratch("one_file")
    _sales("one_file_src").sink_parquet(dir + "/all.parquet", partition_by=List[String]())
    assert_equal(_files(dir), "all.parquet\n")
    assert_equal(_rows(scan_parquet(dir + "/all.parquet")), _SOURCE_ROWS)


def test_an_empty_directory_is_written_into() raises:
    var out = _scratch("empty_target") + "/out"
    makedirs(out, exist_ok=True)
    _sales("empty_target_src").sink_parquet(out, partition_by=["year"])
    assert_equal(_files(out), "year=2027/data_0.parquet\nyear=2028/data_0.parquet\n")
    assert_equal(_tree_rows(out), _SOURCE_ROWS)


def _sink_refusal(frame: LazyFrame, path: String, var by: List[String]) -> KomiraError:
    try:
        frame.sink_parquet(path, partition_by=by^)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "written")


def test_a_missing_column_fails_by_name_and_writes_nothing() raises:
    var out = _scratch("missing") + "/out"
    var e = _sink_refusal(_sales("missing_src"), out, ["year", "day"])
    assert_true(e.stage == Stage.PARSE, String(e))
    assert_equal(e.code.value(), "PLAN_WIRE_PARTITION_COLUMN_MISSING")
    assert_true(
        String(e).find(
            "PLAN_WIRE_PARTITION_COLUMN_MISSING: '" + out + "' (FORMAT 'parquet', COMPRESSION 'zstd', PARTITION_BY"
            " (year, day)): the partition column 'day' is not a column of the plan's output (order_id, amount,"
            " year, month, region)"
        ).or_else(-1)
        >= 0,
        String(e),
    )
    assert_false(exists(out))


def test_unwritable_partition_lists_are_refused() raises:
    var out = _scratch("unwritable") + "/out"
    var frame = _sales("unwritable_src")
    var twice = _sink_refusal(frame, out, ["year", "month", "year"])
    assert_true(twice.stage == Stage.PARSE, String(twice))
    assert_equal(twice.code.value(), "PLAN_WIRE_UNSUPPORTED_WRITE_TARGET")
    assert_true(String(twice).find("the partition column 'year' is named twice").or_else(-1) >= 0, String(twice))
    var every = _sink_refusal(frame.select("year", "month"), out, ["month", "year"])
    assert_equal(every.code.value(), "PLAN_WIRE_UNSUPPORTED_WRITE_TARGET")
    assert_true(
        String(every).find(
            "the partition columns name every column of the plan's output (year, month): no column is left to"
            " write in the files"
        ).or_else(-1)
        >= 0,
        String(every),
    )
    assert_false(exists(out))


def test_a_target_that_holds_a_file_is_refused_at_bind() raises:
    var out = _scratch("full") + "/out"
    makedirs(out, exist_ok=True)
    with open(out + "/old.txt", "w") as f:
        f.write("old\n")
    var e = _sink_refusal(_sales("full_src"), out, ["year"])
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "COPY_TARGET_EXISTS")
    assert_true(
        String(e).find(
            "COPY_TARGET_EXISTS: COPY ... TO '" + out + "' (PARTITION_BY (year)): the directory is not empty;"
            " OVERWRITE, OVERWRITE_OR_IGNORE and APPEND are not supported"
        ).or_else(-1)
        >= 0,
        String(e),
    )
    assert_equal(_files(out), "old.txt\n")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
