"""Partitioned Parquet writes of both frame shapes on the real libkomira: the
pandas-shaped `to_parquet(path, partition_cols=...)` and the polars-shaped
`sink_parquet(PartitionBy(path, key=..., include_key=False))` write a Hive-partitioned directory,
the tree DuckDB's `COPY ... (PARTITION_BY (...))` writes. Every tree is listed and
held to a committed layout, and read back with pyarrow and with komira and
held to committed rows:

- test_to_parquet_partition_cols_writes_the_committed_tree: one level per
  column in the order given, one `data_0.parquet` per directory, the
  partition columns kept out of the files and the rows of each file those of
  its directory; pyarrow and `komira.read_parquet` over the tree read the
  source's rows back;
- test_sink_parquet_partition_by_writes_the_committed_tree: the same tree from
  a polars-shaped frame, read back by `kpl.scan_parquet` of the directory too;
- test_a_string_column_names_its_directories_escaped: one name as a str; NULL
  is `__HIVE_DEFAULT_PARTITION__`, `a/b` is `a%2Fb`, and pyarrow reads the
  values back;
- test_the_codec_applies_to_every_file: to_parquet's snappy default, zstd of
  sink_parquet, and an uncompressed tree;
- test_a_composed_frame_writes_its_own_rows: a filtered, assigned frame
  writes its rows under its own columns;
- test_an_empty_directory_is_written_into: a target that is an empty
  directory is taken;
- test_a_missing_partition_column_fails_by_name_and_writes_nothing: KeyError
  naming the column and the frame's columns, for both shapes, before the
  library is called;
- test_engine_refusals_name_their_code_and_write_nothing: a target that holds
  a file and a target that is a file (COPY_TARGET_EXISTS), a parent that is
  not there (STORAGE_NOT_FOUND), each at bind, and a float partition column
  (COPY_TYPE_UNSUPPORTED); each with its message, and the session writing
  again after them.

The test is of the `run/` family (python/tests/BUCK): `frame_write_partitioned_test`
runs on the real libkomira on each supported minor, with the generated plan
modules, protobuf 7.36.2 and pyarrow.

    test_frame_write_partitioned.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import contextlib
import os
import sys
import tempfile
import types

import pyarrow as pa
import pyarrow.dataset as ds
import pyarrow.parquet as pq

import komira
import komira.pl as kpl
from komira import StorageError, UnsupportedOperation
from komira import _native

SCHEMA = pa.schema(
    [
        ("order_id", pa.int64()),
        ("amount", pa.int64()),
        ("year", pa.int64()),
        ("month", pa.int64()),
        ("region", pa.string()),
        ("x", pa.float64()),
    ]
)
SOURCE = {
    "order_id": [1, 2, 3, 4, 5],
    "amount": [120, 40, 75, 200, 10],
    "year": [2027, 2027, 2028, 2027, 2028],
    "month": [1, 2, 1, 1, 1],
    "region": ["north", "south", "a/b", None, "north"],
    "x": [0.5, 1.5, 2.5, 3.5, 4.5],
}
ROWS = [dict(zip(SOURCE, values)) for values in zip(*SOURCE.values())]

# The tree of a write partitioned by (year, month), and the rows of each file:
# the columns that are not partition columns, in the file's order.
BY_YEAR_MONTH = [
    "year=2027/month=1/data_0.parquet",
    "year=2027/month=2/data_0.parquet",
    "year=2028/month=1/data_0.parquet",
]
BY_YEAR_MONTH_FILES = {
    "year=2027/month=1/data_0.parquet": [
        {"order_id": 1, "amount": 120, "region": "north", "x": 0.5},
        {"order_id": 4, "amount": 200, "region": None, "x": 3.5},
    ],
    "year=2027/month=2/data_0.parquet": [
        {"order_id": 2, "amount": 40, "region": "south", "x": 1.5},
    ],
    "year=2028/month=1/data_0.parquet": [
        {"order_id": 3, "amount": 75, "region": "a/b", "x": 2.5},
        {"order_id": 5, "amount": 10, "region": "north", "x": 4.5},
    ],
}
BY_REGION = [
    "region=__HIVE_DEFAULT_PARTITION__/data_0.parquet",
    "region=a%2Fb/data_0.parquet",
    "region=north/data_0.parquet",
    "region=south/data_0.parquet",
]
FILE_COLUMNS = ["order_id", "amount", "region", "x"]
COLUMNS = "order_id, amount, year, month, region, x"


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


@contextlib.contextmanager
def workspace():
    """A session, the source Parquet file and an empty `out` directory, in a
    directory removed afterwards."""
    with tempfile.TemporaryDirectory() as work:
        parquet = os.path.join(work, "sales.parquet")
        pq.write_table(pa.Table.from_pydict(SOURCE, schema=SCHEMA), parquet)
        out = os.path.join(work, "out")
        os.mkdir(out)
        with komira.Session() as s:
            yield s, types.SimpleNamespace(work=work, parquet=parquet, join=lambda n: os.path.join(out, n))


def pandas_frame(s, p):
    return komira.read_parquet(p.parquet, session=s)


def polars_frame(s, p):
    return kpl.scan_parquet(p.parquet, session=s)


def tree(path):
    """Every file under `path`, relative to it, in sorted order."""
    out = []
    for root, _, files in os.walk(path):
        for name in files:
            out.append(os.path.relpath(os.path.join(root, name), path).replace(os.sep, "/"))
    return sorted(out)


def hive(path, keys):
    """The rows of the tree at `path` as pyarrow reads it with Hive
    partitioning, the partition columns typed as the source types them, by
    order_id."""
    fields = [SCHEMA.field(k) for k in keys]
    dataset = ds.dataset(path, format="parquet", partitioning=ds.partitioning(pa.schema(fields), flavor="hive"))
    return sorted(dataset.to_table().to_pylist(), key=lambda r: r["order_id"])


def by_id(rows):
    return sorted(rows, key=lambda r: r["order_id"])


def check_year_month_tree(path):
    assert tree(path) == BY_YEAR_MONTH, tree(path)
    for name, rows in BY_YEAR_MONTH_FILES.items():
        t = pq.read_table(os.path.join(path, name))
        assert t.schema.names == FILE_COLUMNS, (name, t.schema.names)
        assert by_id(t.to_pylist()) == rows, (name, t.to_pylist())
    assert hive(path, ["year", "month"]) == ROWS


def test_to_parquet_partition_cols_writes_the_committed_tree(lib_dir):
    with workspace() as (s, p):
        out = p.join("by_month")
        assert pandas_frame(s, p).to_parquet(out, partition_cols=["year", "month"]) is None
        check_year_month_tree(out)
        # komira reads the tree back too: the Hive folders are columns after
        # the files' own.
        back = komira.read_parquet(out + "/**/*.parquet", session=s).sort_values("order_id")
        got = back.materialize().to_arrow().to_pylist()
        assert got == [{k: r[k] for k in FILE_COLUMNS + ["year", "month"]} for r in ROWS], got


def test_sink_parquet_partition_by_writes_the_committed_tree(lib_dir):
    with workspace() as (s, p):
        out = p.join("by_month")
        assert polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key=["year", "month"], include_key=False)) is None
        check_year_month_tree(out)
        # A directory is read with its Hive folders as columns.
        got = kpl.scan_parquet(out, session=s).sort("order_id").collect().to_arrow().to_pylist()
        assert got == [{k: r[k] for k in FILE_COLUMNS + ["year", "month"]} for r in ROWS], got


def test_a_string_column_names_its_directories_escaped(lib_dir):
    with workspace() as (s, p):
        for i, write in enumerate(
            (
                lambda out: pandas_frame(s, p).to_parquet(out, partition_cols="region"),
                lambda out: polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key="region", include_key=False)),
            )
        ):
            out = p.join(f"by_region_{i}")
            write(out)
            assert tree(out) == BY_REGION, tree(out)
            assert pq.read_table(os.path.join(out, BY_REGION[0])).to_pylist() == [
                {"order_id": 4, "amount": 200, "year": 2027, "month": 1, "x": 3.5}
            ]
            assert hive(out, ["region"]) == ROWS


def test_the_codec_applies_to_every_file(lib_dir):
    with workspace() as (s, p):
        cases = (
            (lambda out: pandas_frame(s, p).to_parquet(out, partition_cols=["year"]), "SNAPPY"),
            (lambda out: pandas_frame(s, p).to_parquet(out, partition_cols=["year"], compression=None), "UNCOMPRESSED"),
            (lambda out: polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key=["year"], include_key=False)), "ZSTD"),
            (lambda out: polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key=["year"], include_key=False), compression="gzip"), "GZIP"),
        )
        for i, (write, want) in enumerate(cases):
            out = p.join(f"codec_{i}")
            write(out)
            assert tree(out) == ["year=2027/data_0.parquet", "year=2028/data_0.parquet"], tree(out)
            for name in tree(out):
                got = pq.ParquetFile(os.path.join(out, name)).metadata.row_group(0).column(0).compression
                assert got == want, (want, name, got)
            assert hive(out, ["year"]) == ROWS


def test_a_composed_frame_writes_its_own_rows(lib_dir):
    with workspace() as (s, p):
        df = pandas_frame(s, p)
        composed = df[df["amount"] > 50].assign(double=lambda d: d["amount"] * 2)[["order_id", "double", "year"]]
        out = p.join("composed")
        composed.to_parquet(out, partition_cols=["year"])
        assert tree(out) == ["year=2027/data_0.parquet", "year=2028/data_0.parquet"], tree(out)
        assert by_id(pq.read_table(os.path.join(out, "year=2027/data_0.parquet")).to_pylist()) == [
            {"order_id": 1, "double": 240},
            {"order_id": 4, "double": 400},
        ]
        assert pq.read_table(os.path.join(out, "year=2028/data_0.parquet")).to_pylist() == [
            {"order_id": 3, "double": 150}
        ]


def test_an_empty_directory_is_written_into(lib_dir):
    with workspace() as (s, p):
        out = p.join("empty")
        os.mkdir(out)
        polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key=["year", "month"], include_key=False))
        check_year_month_tree(out)


def test_a_missing_partition_column_fails_by_name_and_writes_nothing(lib_dir):
    with workspace() as (s, p):
        out = p.join("missing")
        for call in (
            lambda: pandas_frame(s, p).to_parquet(out, partition_cols=["year", "day"]),
            lambda: polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key=["year", "day"], include_key=False)),
        ):
            e = raised(call)
            assert type(e) is KeyError, repr(e)
            assert e.args[0] == f"no column named 'day' in this frame; the frame's columns are: {COLUMNS}", e.args
            assert not os.path.exists(out)


def test_engine_refusals_name_their_code_and_write_nothing(lib_dir):
    with workspace() as (s, p):
        full = p.join("full")
        os.mkdir(full)
        with open(os.path.join(full, "old.txt"), "w") as f:
            f.write("old\n")
        a_file = p.join("sales.parquet")
        with open(a_file, "w") as f:
            f.write("not a directory\n")
        missing = os.path.join(p.work, "no", "out")
        cases = (
            (
                full,
                ["year"],
                UnsupportedOperation,
                "COPY_TARGET_EXISTS",
                "bind",
                f"COPY_TARGET_EXISTS: COPY ... TO '{full}' (PARTITION_BY (year)): the directory is not empty; "
                "OVERWRITE, OVERWRITE_OR_IGNORE and APPEND are not supported",
            ),
            (
                a_file,
                ["year"],
                UnsupportedOperation,
                "COPY_TARGET_EXISTS",
                "bind",
                f"COPY_TARGET_EXISTS: COPY ... TO '{a_file}' (PARTITION_BY (year)): it is a file, not a directory; "
                "OVERWRITE is not supported",
            ),
            (
                missing,
                ["year"],
                StorageError,
                "STORAGE_NOT_FOUND",
                "bind",
                f"STORAGE_NOT_FOUND: COPY ... TO '{missing}' (PARTITION_BY (year)): "
                f"the directory '{os.path.dirname(missing)}' does not exist",
            ),
        )
        for path, columns, cls, code, step, message in cases:
            for call in (
                lambda: pandas_frame(s, p).to_parquet(path, partition_cols=columns),
                lambda: polars_frame(s, p).sink_parquet(kpl.PartitionBy(path, key=columns, include_key=False)),
            ):
                e = raised(call)
                assert type(e) is cls, repr(e)
                assert (e.code, e.step) == (code, step), (e.code, e.step)
                assert message in str(e), str(e)
        assert tree(full) == ["old.txt"]
        with open(a_file) as f:
            assert f.read() == "not a directory\n"
        assert not os.path.exists(os.path.dirname(missing))

        out = p.join("by_float")
        for call in (
            lambda: pandas_frame(s, p).to_parquet(out, partition_cols=["year", "x"]),
            lambda: polars_frame(s, p).sink_parquet(kpl.PartitionBy(out, key=["year", "x"], include_key=False)),
        ):
            e = raised(call)
            assert type(e) is UnsupportedOperation, repr(e)
            assert e.code == "COPY_TYPE_UNSUPPORTED", e.code
            assert f"COPY_TYPE_UNSUPPORTED: COPY ... TO '{out}' (PARTITION_BY (year, x)): column 'x' has type " in str(e), str(e)
            assert not os.path.exists(out)

        # The session writes again.
        good = p.join("after")
        pandas_frame(s, p).to_parquet(good, partition_cols=["year", "month"])
        check_year_month_tree(good)


TESTS = [
    test_to_parquet_partition_cols_writes_the_committed_tree,
    test_sink_parquet_partition_by_writes_the_committed_tree,
    test_a_string_column_names_its_directories_escaped,
    test_the_codec_applies_to_every_file,
    test_a_composed_frame_writes_its_own_rows,
    test_an_empty_directory_is_written_into,
    test_a_missing_partition_column_fails_by_name_and_writes_nothing,
    test_engine_refusals_name_their_code_and_write_nothing,
]


def main(args):
    # Absolute, since the paths the rule passes are relative to where the
    # action started.
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    for test in TESTS:
        test(lib_dir)
        print("ok", test.__name__)
    print("frame partitioned writes: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
