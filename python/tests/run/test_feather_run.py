"""`komira.read_feather` on the real libkomira: a Feather v2 file (the Arrow IPC
File format) written by pyarrow is read through komira_arrow_binding and run
through komira_plan_stream, and its answer is pyarrow's own reading of the same
file (`pyarrow.feather.read_table`):

- one file per body codec (uncompressed, lz4, zstd), written with several
  record batches, holding an int64 with nulls, a float64 with NaN and nulls, a
  bool with nulls, a string with nulls, a dictionary of strings (a pandas
  category's Arrow form), timestamp[ns] naive and with the timezone UTC,
  timestamp[ms] and date32: every column's Arrow type (unit and timezone
  included) and every value equals pyarrow's, except that the dictionary
  column is read as the strings it stands for;
- a filter, a projection, `columns=` (in the order it names), an aggregate and
  a sort over the file equal the same work done on pyarrow's table;
- a file of no row, a file of one record batch and a file of one column read
  the same way;
- an Arrow IPC stream, a Parquet file, a file with a decimal column and a file
  that is not there are refused at the reader, each with the engine's message
  word for word, and the session answers after each;
- `columns=` names a column the file lacks: `KeyError`; a library older than
  1.13 refuses `read_feather` by the call's name (test_minor.py).

The test is of the `run/` family (python/tests/BUCK): `feather_run_test` runs
on the real libkomira on each supported minor, with the generated plan
modules, protobuf 7.36.2 and pyarrow.

    test_feather_run.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import contextlib
import math
import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.feather as feather
import pyarrow.parquet as pq

import komira
from komira import KomiraError, _native

TEXT_TYPES = (pa.string(), pa.large_string(), pa.string_view())
ROWS = 11


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refused(call, cls, message):
    """`call` raises exactly `cls` with exactly `message`; the error."""
    e = raised(call)
    assert (isinstance(e, cls) if cls is KomiraError else type(e) is cls) and str(e) == message, repr(e)
    return e


def source_table(rows=ROWS):
    ids = list(range(1, rows + 1))
    pick = lambda values: [values[i % len(values)] for i in range(rows)]
    categories = pa.DictionaryArray.from_arrays(
        pa.array(pick([0, 1, None, 2, 1]), pa.int32()), pa.array(["red", "green", "blue"])
    )
    return pa.table(
        {
            "id": pa.array(ids, pa.int64()),
            "n": pa.array(pick([10, None, -5, 7, 0, 3]), pa.int64()),
            "x": pa.array(pick([1.5, float("nan"), None, -2.5, 0.0]), pa.float64()),
            "flag": pa.array(pick([True, False, None]), pa.bool_()),
            "s": pa.array(pick(["b", "a", None, "", "ccc"]), pa.string()),
            "cat": categories,
            "ts_ns": pa.array(pick([1, 1_700_000_000_123_456_789, None, -5]), pa.timestamp("ns")),
            "ts_utc": pa.array(pick([0, 1_700_000_000_123_456_789, None]), pa.timestamp("ns", tz="UTC")),
            "ts_ms": pa.array(pick([1_700_000_000_123, None, 7]), pa.timestamp("ms")),
            "d": pa.array(pick([0, 19_000, None, -1]), pa.date32()),
        }
    )


def write(path, table, codec="uncompressed", chunksize=3):
    feather.write_feather(table, path, compression=codec, chunksize=chunksize)
    return path


def storage(column):
    """The column as integers, for the types whose Python values lose precision."""
    t = column.type
    if pa.types.is_timestamp(t) or pa.types.is_duration(t):
        return column.cast(pa.int64())
    if pa.types.is_date32(t):
        return column.cast(pa.int32())
    return column


def cell(value):
    return "NaN" if isinstance(value, float) and math.isnan(value) else value


def values(column):
    return [cell(v) for v in storage(column).to_pylist()]


def same_table(got, want, what):
    """`got` has `want`'s columns, in order, each of `want`'s type (a dictionary
    of strings as a string) and with its values, row for row."""
    assert got.column_names == want.column_names, (what, got.column_names, want.column_names)
    assert got.num_rows == want.num_rows, (what, got.num_rows, want.num_rows)
    for name in want.column_names:
        expected = want.column(name)
        if pa.types.is_dictionary(expected.type):
            expected = expected.cast(pa.string())
        actual = got.column(name)
        if expected.type == pa.string():
            assert actual.type in TEXT_TYPES, (what, name, actual.type)
        else:
            assert actual.type == expected.type, (what, name, actual.type, expected.type)
        assert values(actual) == values(expected), (what, name, values(actual), values(expected))


def by_id(table):
    return table.sort_by("id")


def answer(frame):
    return by_id(frame.materialize().to_arrow())


@contextlib.contextmanager
def workspace():
    with tempfile.TemporaryDirectory() as work:
        with komira.Session() as s:
            yield s, work


def test_every_body_codec_equals_pyarrow(lib_dir):
    """Uncompressed, lz4 and zstd files of several record batches read as pyarrow reads them."""
    with workspace() as (s, work):
        table = source_table()
        for codec in ("uncompressed", "lz4", "zstd"):
            path = write(os.path.join(work, codec + ".arrow"), table, codec)
            assert pa.ipc.open_file(path).num_record_batches > 1, codec
            df = komira.read_feather(path, session=s)
            assert df.columns == table.column_names, (codec, df.columns)
            same_table(answer(df), by_id(feather.read_table(path)), codec)


def test_types_keep_unit_width_and_timezone(lib_dir):
    """A timestamp keeps its unit and its timezone, a date32 stays a date32, a dictionary of strings reads as strings."""
    with workspace() as (s, work):
        path = write(os.path.join(work, "types.arrow"), source_table(), "lz4")
        got = answer(komira.read_feather(path, session=s))
        assert got.schema.field("ts_ns").type == pa.timestamp("ns"), got.schema
        assert got.schema.field("ts_utc").type == pa.timestamp("ns", tz="UTC"), got.schema
        assert got.schema.field("ts_ms").type == pa.timestamp("ms"), got.schema
        assert got.schema.field("d").type == pa.date32(), got.schema
        assert got.schema.field("cat").type in TEXT_TYPES, got.schema
        assert got.column("cat").to_pylist() == [
            ["red", "green", None, "blue", "green"][i % 5] for i in range(ROWS)
        ]


def test_filter_projection_columns_and_aggregate(lib_dir):
    """A filter, a projection, `columns=`, an aggregate and a sort equal the work done on pyarrow's table."""
    with workspace() as (s, work):
        table = source_table()
        path = write(os.path.join(work, "t.arrow"), table, "zstd")
        want = by_id(feather.read_table(path))
        df = komira.read_feather(path, session=s)

        kept = answer(df[df["n"] > 2])
        mask = pc.greater(want.column("n"), 2)
        same_table(kept, want.filter(mask), "filter")

        same_table(answer(df[["s", "id"]]), want.select(["s", "id"]), "projection")

        same_table(answer(komira.read_feather(path, ["x", "id"], session=s)), want.select(["x", "id"]), "columns")
        same_table(
            answer(komira.read_feather(path, columns=("ts_utc", "id", "n"), session=s)),
            want.select(["ts_utc", "id", "n"]),
            "columns tuple",
        )

        total = df.agg(total=("n", "sum"), top=("id", "max")).materialize().to_arrow().to_pylist()
        assert total == [{"total": pc.sum(want.column("n")).as_py(), "top": ROWS}], total

        ordered = df.sort_values("id", ascending=False).head(3).materialize().to_arrow()
        assert ordered.column("id").to_pylist() == [ROWS, ROWS - 1, ROWS - 2], ordered.column("id").to_pylist()

        assert path in df.explain()


def test_small_files(lib_dir):
    """A file of no row, of one row and of one column."""
    with workspace() as (s, work):
        table = source_table()
        for name, part in (
            ("empty", table.slice(0, 0)),
            ("single", table.slice(0, 1)),
            ("one_column", table.select(["id"])),
        ):
            path = write(os.path.join(work, name + ".arrow"), part)
            df = komira.read_feather(path, session=s)
            assert df.columns == part.column_names, (name, df.columns)
            same_table(answer(df), by_id(feather.read_table(path)), name)


def test_columns_names_a_column_the_file_lacks(lib_dir):
    """`columns=` with a name the file lacks is a KeyError naming the frame's columns; a wrong kind of `columns` is a TypeError."""
    with workspace() as (s, work):
        path = write(os.path.join(work, "t.arrow"), source_table().select(["id", "n"]))
        e = raised(lambda: komira.read_feather(path, ["id", "nope"], session=s))
        assert type(e) is KeyError and e.args[0] == "no column named 'nope' in this frame; the frame's columns are: id, n", repr(e)
        e = raised(lambda: komira.read_feather(path, "id", session=s))
        assert type(e) is TypeError and str(e) == "read_feather: columns must be a list of column names, not a str", repr(e)


def test_refusals_at_the_reader(lib_dir):
    """A stream, a Parquet file, a decimal or large_binary column and a missing file are refused with the engine's message, and the session answers after."""
    not_a_file = (
        "arrow ipc: '{}' is not an Arrow IPC file (it does not start and end with ARROW1); "
        "an Arrow IPC stream is not read"
    )
    with workspace() as (s, work):
        table = source_table()
        good = write(os.path.join(work, "good.arrow"), table)
        stream = os.path.join(work, "stream.arrow")
        with pa.OSFile(stream, "wb") as sink, pa.ipc.new_stream(sink, table.schema) as writer:
            writer.write_table(table)
        parquet = os.path.join(work, "t.parquet")
        pq.write_table(table, parquet)
        empty = os.path.join(work, "empty.arrow")
        with open(empty, "wb"):
            pass
        for path in (stream, parquet, empty):
            e = refused(lambda: komira.read_feather(path, session=s), KomiraError, not_a_file.format(path))
            assert (e.status, e.step) == (-3, "bind"), (e.status, e.step)
            assert str(e) == _native.load().last_error(s._ctx), str(e)

        decimals = os.path.join(work, "decimals.arrow")
        feather.write_feather(pa.table({"id": pa.array([1], pa.int64()), "d": pa.array([1], pa.decimal128(10, 2))}), decimals)
        want = "arrow ipc: '{}' has column 'd' of type decimal128, which komira does not read".format(decimals)
        refused(lambda: komira.read_feather(decimals, session=s), KomiraError, want)

        wide_bytes = os.path.join(work, "large_binary.arrow")
        feather.write_feather(pa.table({"b": pa.array([b"x"], pa.large_binary())}), wide_bytes)
        want = "arrow ipc: '{}' has column 'b' of type large_binary, which komira does not read".format(wide_bytes)
        refused(lambda: komira.read_feather(wide_bytes, session=s), KomiraError, want)

        missing = os.path.join(work, "missing.arrow")
        e = raised(lambda: komira.read_feather(missing, session=s))
        assert isinstance(e, KomiraError) and e.status == -3, repr(e)
        assert str(e).startswith("arrow ipc: '{}' cannot be opened: ".format(missing)), str(e)

        # A wrong session is a TypeError before the library is called.
        refused(lambda: komira.read_feather(good, session="s"), TypeError, "session must be a komira Session, not str")
        # The session answers after every refusal.
        same_table(answer(komira.read_feather(good, session=s)), by_id(feather.read_table(good)), "after refusals")


def test_a_file_changed_after_the_read_is_refused_at_the_terminal(lib_dir):
    """The frame reads the file when it runs: a column bound at one type and found at another is refused by name."""
    with workspace() as (s, work):
        path = write(os.path.join(work, "t.arrow"), pa.table({"id": pa.array([1, 2], pa.int64())}))
        df = komira.read_feather(path, session=s)
        write(path, pa.table({"id": pa.array([1.5, 2.5], pa.float64())}))
        e = raised(df.materialize)
        assert isinstance(e, KomiraError) and e.status == -3, repr(e)
        assert "id" in str(e) and path in str(e), str(e)


def test_a_large_string_column_reads_as_strings(lib_dir):
    """A large_string column, with a NULL and over several batches, reads as its strings."""
    with workspace() as (s, work):
        table = pa.table(
            {
                "id": pa.array(range(7), pa.int64()),
                "l": pa.array(["a", "bb", None, "", "dddd", "e" * 40, "f"], pa.large_string()),
            }
        )
        path = os.path.join(work, "large_string.arrow")
        feather.write_feather(table, path, compression="uncompressed", chunksize=3)
        got = by_id(answer(komira.read_feather(path, session=s)))
        assert got.column("id").to_pylist() == list(range(7)), got
        assert got.column("l").to_pylist() == table.column("l").to_pylist(), got
        assert got.schema.field("l").type in TEXT_TYPES, got.schema


TESTS = [
    test_every_body_codec_equals_pyarrow,
    test_types_keep_unit_width_and_timezone,
    test_filter_projection_columns_and_aggregate,
    test_small_files,
    test_columns_names_a_column_the_file_lacks,
    test_a_large_string_column_reads_as_strings,
    test_refusals_at_the_reader,
    test_a_file_changed_after_the_read_is_refused_at_the_terminal,
]


def main(args):
    # Absolute, since the paths the rule passes are relative to where the
    # action started.
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1013, komira.abi_version()
    for test in TESTS:
        test(lib_dir)
        print("ok", test.__name__)
    print("feather: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
