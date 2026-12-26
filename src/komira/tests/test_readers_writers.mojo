"""komira's readers and writers against libkomira itself: `scan_csv` and
`scan_ndjson` start a LazyFrame over a CSV or newline-delimited JSON file, and
`sink_parquet`, `sink_csv` and `sink_ndjson` write a frame's rows to a file,
each through the plan door.

Each test writes its input as text under the test's scratch directory, as a
user's program can, and checks the answer against a committed table: its
column names, its column types (`str`, `f64`, `i64`) and its cells.

What it holds:
- scan_csv and scan_ndjson read the same rows to the same table: a string, a
  float and an integer column with a NULL, typed as the library infers them;
- the verbs run over a CSV frame as over a Parquet one (group_by, agg, sort);
- scan_csv reads another separator and a file with no header line, whose
  columns the library names;
- each sink writes a file its reader reads back to the source frame's table:
  sink_parquet at every codec it takes, read by scan_parquet; sink_csv, read
  by scan_csv, starting with its header line; sink_ndjson, read by
  scan_ndjson; a gzip or zstd text file starts with that codec's magic bytes;
- a sink replaces an existing file;
- a write's answer is one row of `Count`, and any other answer (other
  columns, another name, other rows) is RESULT_NOT_READ at RUNTIME;
- what the library refuses, with its stage, step, status and, where the
  library names one, its code: a CSV or JSON file that is not there (at BIND,
  naming the path), a URL read as CSV or JSON or written by a sink
  (STORAGE_URL_REFUSED), and a sink into a directory that is not there
  (STORAGE_NOT_FOUND, at RUNTIME, leaving no file).
"""

from std.os import getenv, makedirs
from std.os.path import exists
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, Result, col, scan_csv, scan_ndjson, scan_parquet
from komira._run import check_written
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _write(path: String, text: String) raises -> String:
    with open(path, "w") as f:
        f.write(text)
    return path


def _bytes(path: String) raises -> List[UInt8]:
    return Path(path).read_bytes()


comptime _CSV = "city,fare,n\nParis,8.5,1\nLyon,12.0,2\nLyon,30.25,\n"
comptime _NDJSON = (
    '{"city":"Paris","fare":8.5,"n":1}\n{"city":"Lyon","fare":12.0,"n":2}\n{"city":"Lyon","fare":30.25,"n":null}\n'
)

# The trips sorted by fare, as every reader reads them.
comptime _TRIPS = (
    "+-------+-------+------+\n"
    + "| city  | fare  | n    |\n"
    + "| str   | f64   | i64  |\n"
    + "+-------+-------+------+\n"
    + "| Paris |   8.5 |    1 |\n"
    + "| Lyon  |  12.0 |    2 |\n"
    + "| Lyon  | 30.25 | NULL |\n"
    + "+-------+-------+------+\n"
    + "3 rows"
)


def _csv(name: String) raises -> String:
    return _write(_scratch(name) + "/trips.csv", _CSV)


def _table(frame: LazyFrame) raises -> String:
    return String(frame.sort("fare").collect())


def test_scan_csv_reads_the_inferred_types() raises:
    assert_equal(_table(scan_csv(_csv("csv_types"))), _TRIPS)


def test_scan_ndjson_reads_the_same_table() raises:
    var path = _write(_scratch("ndjson_types") + "/trips.ndjson", _NDJSON)
    assert_equal(_table(scan_ndjson(path)), _TRIPS)


def test_the_verbs_run_over_a_csv_frame() raises:
    var trips = scan_csv(_csv("csv_verbs"))
    var result = (
        trips.filter(col("fare") > 5.0)
        .group_by("city")
        .agg(col("fare").sum().alias("total"), col("fare").count().alias("trips"))
        .sort("city")
        .collect()
    )
    assert_equal(
        String(result),
        "+-------+-------+-------+\n"
        + "| city  | total | trips |\n"
        + "| str   | f64   | i64   |\n"
        + "+-------+-------+-------+\n"
        + "| Lyon  | 42.25 |     2 |\n"
        + "| Paris |   8.5 |     1 |\n"
        + "+-------+-------+-------+\n"
        + "2 rows",
    )


def test_scan_csv_takes_a_separator_and_no_header() raises:
    var path = _write(_scratch("csv_options") + "/t.csv", "Paris;1\nLyon;2\n")
    var result = scan_csv(path, separator=";", has_header=False).collect()
    assert_equal(result.num_rows(), 2)
    assert_equal(result.num_columns(), 2)
    var first = result.column_names()[0]
    var sorted = scan_csv(path, separator=";", has_header=False).sort(first).collect()
    assert_equal(sorted.table().value_str(0, 0), "Lyon")
    assert_equal(sorted.table().value_i64(1, 0), 2)


def test_sink_parquet_writes_every_codec() raises:
    var dir = _scratch("sink_parquet")
    var trips = scan_csv(_csv("sink_parquet_src"))
    var codecs: List[String] = ["zstd", "snappy", "gzip", "lz4", "uncompressed"]
    for codec in codecs:
        var out = dir + "/" + codec + ".parquet"
        trips.sink_parquet(out, compression=codec)
        assert_equal(_table(scan_parquet(out)), _TRIPS, codec)
    var out = dir + "/default.parquet"
    trips.sink_parquet(out)
    assert_equal(_table(scan_parquet(out)), _table(trips))
    # maintain_order takes either value.
    trips.sink_parquet(out, maintain_order=False)
    assert_equal(_table(scan_parquet(out)), _TRIPS)


def test_sink_csv_writes_a_header_and_reads_back() raises:
    var dir = _scratch("sink_csv")
    var trips = scan_ndjson(_write(dir + "/trips.ndjson", _NDJSON))
    var out = dir + "/out.csv"
    trips.sink_csv(out)
    var text = String(from_utf8_lossy=Span(_bytes(out)))
    assert_true(text.startswith("city,fare,n\n"), text)
    assert_equal(_table(scan_csv(out)), _TRIPS)
    # The defaults spelled out are taken, null_value also as "".
    trips.sink_csv(out, include_header=True, separator=",", line_terminator="\n", quote_char='"', null_value=String(""))
    assert_equal(_table(scan_csv(out)), _TRIPS)


def test_sink_ndjson_reads_back() raises:
    var dir = _scratch("sink_ndjson")
    var out = dir + "/out.ndjson"
    scan_csv(_csv("sink_ndjson_src")).sink_ndjson(out)
    assert_equal(_table(scan_ndjson(out)), _TRIPS)


def _starts_with(bytes: List[UInt8], magic: List[UInt8]) -> Bool:
    if len(bytes) < len(magic):
        return False
    for i in range(len(magic)):
        if bytes[i] != magic[i]:
            return False
    return True


def test_a_compressed_text_file_has_its_codec() raises:
    var dir = _scratch("sink_codecs")
    var trips = scan_csv(_csv("sink_codecs_src"))
    var gzip: List[UInt8] = [0x1F, 0x8B]
    var zstd: List[UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
    trips.sink_csv(dir + "/t.csv.gz", compression="gzip")
    assert_true(_starts_with(_bytes(dir + "/t.csv.gz"), gzip))
    trips.sink_ndjson(dir + "/t.ndjson.zst", compression="zstd")
    assert_true(_starts_with(_bytes(dir + "/t.ndjson.zst"), zstd))
    # The extension is not read: a .gz name is written as plain text.
    trips.sink_csv(dir + "/plain.csv.gz")
    assert_false(_starts_with(_bytes(dir + "/plain.csv.gz"), gzip))


def test_a_sink_replaces_an_existing_file() raises:
    var dir = _scratch("replace")
    var out = _write(dir + "/out.csv", "old\n")
    var trips = scan_csv(_csv("replace_src"))
    trips.filter(col("city") == "Paris").sink_csv(out)
    var result = scan_csv(out).collect()
    assert_equal(result.num_rows(), 1)
    assert_equal(result.table().value_str(0, 0), "Paris")


def _written_refusal(result: Result) -> KomiraError:
    try:
        check_written(result)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "taken")


def test_a_write_answers_one_row_of_count() raises:
    var trips = scan_csv(_csv("count"))
    var e = _written_refusal(trips.collect())
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_equal(String(e), "the library answered a write with 3 rows of the columns (city, fare, n), not one row of Count")
    e = _written_refusal(trips.select("n").head(1).collect())
    assert_equal(String(e), "the library answered a write with 1 rows of the columns (n), not one row of Count")
    e = _written_refusal(trips.select(col("n").alias("Count")).collect())
    assert_equal(String(e), "the library answered a write with 3 rows of the columns (Count), not one row of Count")
    check_written(trips.select(col("n").alias("Count")).head(1).collect())


def _collect_refusal(frame: LazyFrame) -> KomiraError:
    try:
        _ = frame.collect()
    except e:
        return e^
    return KomiraError(Stage.SETUP, "collected")


def _sink_refusal(frame: LazyFrame, path: String) -> KomiraError:
    try:
        frame.sink_csv(path)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "written")


def test_a_missing_file_is_refused_at_bind() raises:
    var dir = _scratch("missing")
    var frames: List[LazyFrame] = [scan_csv(dir + "/nosuch.csv"), scan_ndjson(dir + "/nosuch.ndjson")]
    for frame in frames:
        var e = _collect_refusal(frame)
        assert_true(e.stage == Stage.BIND, String(e))
        assert_equal(e.step.value(), "bind")
        assert_equal(e.status.value(), -3)
        assert_true(String(e).find(dir + "/nosuch.").or_else(-1) >= 0, String(e))


def test_a_url_is_refused_by_the_library() raises:
    var frames: List[LazyFrame] = [scan_csv("s3://bucket/t.csv"), scan_ndjson("s3://bucket/t.ndjson")]
    for frame in frames:
        var e = _collect_refusal(frame)
        assert_equal(e.code.value(), "STORAGE_URL_REFUSED", String(e))
        assert_true(e.stage == Stage.BIND)
        assert_equal(e.step.value(), "bind")
    var e = _sink_refusal(scan_csv(_csv("url_sink")), "s3://bucket/o.csv")
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED", String(e))
    assert_equal(e.step.value(), "bind")


def test_a_missing_directory_is_refused_at_runtime() raises:
    var missing = _scratch("no_dir") + "/no_such_directory/o.csv"
    var e = _sink_refusal(scan_csv(_csv("no_dir_src")), missing)
    assert_equal(e.code.value(), "STORAGE_NOT_FOUND", String(e))
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.step.value(), "execute")
    assert_false(exists(missing))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
