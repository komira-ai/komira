"""The data an object-store test serves, written as local Parquet files by the
`komira` package's own writer, and the comparison of a frame over a store with
the same frame over the local files.

`Lake.write(name)` writes, under the test's scratch directory:
- `readings.parquet`: every row of the table, one file;
- `parts/part-0.parquet` and `parts/part-1.parquet`: the same rows cut in two
  (ids below `CUT`, then the rest), for a glob of two objects.

The table has `ROWS` rows: `id` (Int64, 0 to ROWS - 1), `value` (Float64,
id * 0.25) and `city` (String, `c<id % 97>`). The store serves the bytes of
these files (`object_bytes`), so a remote frame and a local one read the same
bytes, and `assert_same_answers` holds the two frames to the same rows in id
order and the same aggregate.
"""

from std.os import makedirs
from std.testing import assert_equal

from komira import LazyFrame, Result, col, scan_csv, scan_parquet
from runtime_paths import test_tmpdir

comptime ROWS = 3000
"""The rows of the table."""
comptime CUT = 1800
"""The first id of the second part."""


def _csv(first: Int, end: Int) -> String:
    var text = String("id,value,city\n")
    for i in range(first, end):
        text += String(i) + "," + String(Float64(i) * 0.25) + ",c" + String(i % 97) + "\n"
    return text^


def _parquet(dir: String, name: String, first: Int, end: Int) raises -> String:
    """The rows `first` to `end` - 1 as the Parquet file `dir/name.parquet`,
    written through a CSV file beside it."""
    var csv = dir + "/" + name + ".csv"
    with open(csv, "w") as f:
        f.write(_csv(first, end))
    var out = dir + "/" + name + ".parquet"
    scan_csv(csv).sink_parquet(out)
    return out


def object_bytes(path: String) raises -> List[UInt8]:
    """The bytes of the local file `path`, as a store serves them."""
    with open(path, "r") as f:
        return f.read_bytes()


struct Lake(Movable):
    """The local files of the table (module header)."""

    var readings: String
    var parts: List[String]
    var parts_glob: String

    def __init__(out self, *, var readings: String, var parts: List[String], var parts_glob: String):
        self.readings = readings^
        self.parts = parts^
        self.parts_glob = parts_glob^

    @staticmethod
    def write(name: String) raises -> Lake:
        """The files of the table under `<TEST_TMPDIR>/<name>`."""
        var dir = test_tmpdir() + "/" + name
        makedirs(dir + "/parts", exist_ok=True)
        var readings = _parquet(dir, "readings", 0, ROWS)
        var parts: List[String] = [
            _parquet(dir + "/parts", "part-0", 0, CUT),
            _parquet(dir + "/parts", "part-1", CUT, ROWS),
        ]
        return Lake(readings=readings^, parts=parts^, parts_glob=dir + "/parts/*.parquet")


def rows(result: Result) raises -> List[String]:
    """Every row of `result` as `id|value|city`, in the result's order."""
    var out = List[String]()
    ref table = result.table()
    for r in range(result.num_rows()):
        out.append(String(table.value_i64(0, r)) + "|" + String(table.value_f64(1, r)) + "|" + table.value_str(2, r))
    return out^


def aggregate(frame: LazyFrame) raises -> String:
    """The printed answer of a count, a sum of id and the least and greatest
    value of `frame`: one row."""
    return String(
        frame.select(
            col("id").count().alias("n"),
            col("id").sum().alias("ids"),
            col("value").min().alias("lo"),
            col("value").max().alias("hi"),
        ).collect()
    )


def assert_same_answers(remote: LazyFrame, local: LazyFrame, expected_rows: Int) raises:
    """`remote` gives the rows of `local` in id order, `expected_rows` of
    them, and the same aggregate."""
    var want = rows(local.sort("id").collect())
    assert_equal(len(want), expected_rows)
    var got = rows(remote.sort("id").collect())
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])
    assert_equal(aggregate(remote), aggregate(local))
