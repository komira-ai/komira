"""`komira.read_orc` on the real libkomira: ORC files are read through
komira_orc_binding and run through the plan door, and every answer is checked
by value.

- the six ORC files pyarrow's ORC C++ writer wrote
  (src/tests/e2e/komira_formats_e2e/tests/fixtures/orc, their generator
  beside them): uncompressed, zlib, snappy, zstd and lz4 copies of one
  1200-row table of an int64 `id`, a string `label`, an int64 `nint` and a
  float64 `nflt`, each nullable column null on its own cadence, and a
  3000-row file of several stripes with a bool `flag`: every column's type,
  every value and every NULL equal the generator's rules, row for row;
- `columns=` keeps the named columns in the file's order, not the list's, as
  pandas' `read_orc` does, and a name the file lacks is a `KeyError`;
- a filter and an aggregate over a file equal the generator's rules;
- the other column types a scan reads (int8, int16, int32, float32, date32),
  written here by pyarrow, read as pyarrow reads them;
- the binding `read_orc` builds its plan on is the binding the library
  answers for the file, the one SQL's `read_orc('path')` scans;
- refused at the reader with the engine's message: a file that is not there,
  an empty file and a file that is not ORC (a Parquet file) as `BindError`
  (the footer message, code `SQL_BIND_ERROR`), a timestamp column and a glob
  as `UnsupportedOperation` (code `SQL_NOT_SUPPORTED`); the session answers
  after each.

`read_orc_test` (python/tests/BUCK) runs it on each supported minor with the
generated plan modules, protobuf 7.36.2 and pyarrow.

    test_read_orc.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`, `<dir>/orc/` holds the
six fixtures and `<dir>/two_columns.parquet` is a Parquet file
(`--runtime-dir`, which the rule passes, is not read).
"""

import contextlib
import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.orc as orc

import komira
from komira import BindError, UnsupportedOperation, _native
from komira._plan._wire import pb

TEXT_TYPES = (pa.string(), pa.large_string(), pa.string_view())
CAT = ["x", "y", "z", "w"]
CODECS = ("mixed", "codec_zlib", "codec_snappy", "codec_zstd", "codec_lz4")
FOOTER = "SQL bind error: read_orc('{}') cannot read the file's footer: "
TYPES_READ = "BOOLEAN, TINYINT, SMALLINT, INTEGER, BIGINT, FLOAT, DOUBLE, VARCHAR and DATE"


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def fixture(lib_dir, name):
    return os.path.join(lib_dir, "orc", "pyarrow_nullable_" + name + ".orc")


def nullable_mixed(rows=1200):
    """The columns of pyarrow_nullable_*.orc, by the generator's rules."""
    return {
        "id": list(range(rows)),
        "label": [None if i % 3 == 0 else CAT[i % 4] for i in range(rows)],
        "nint": [None if i % 5 == 0 else i * 10 for i in range(rows)],
        "nflt": [None if i % 7 == 0 else float(i) + 0.5 for i in range(rows)],
    }


def multistripe(rows=3000):
    """The columns of pyarrow_multistripe_nullable.orc, by the generator's rules."""
    return {
        "id": list(range(rows)),
        "label": [None if i % 4 == 0 else CAT[i % 4] for i in range(rows)],
        "flag": [None if i % 6 == 0 else i % 2 == 0 for i in range(rows)],
    }


def answer(frame):
    return frame.materialize().to_arrow().sort_by("id")


def same_columns(got, want, what):
    """`got` holds exactly the columns of `want`, in its order, value for value."""
    assert got.column_names == list(want), (what, got.column_names, list(want))
    for name, values in want.items():
        assert got.column(name).to_pylist() == values, (what, name)


@contextlib.contextmanager
def workspace():
    with tempfile.TemporaryDirectory() as work:
        with komira.Session() as s:
            yield s, work


def test_each_pyarrow_fixture_reads_by_value(lib_dir):
    """The five codec copies and the multistripe file give their generator's values and types."""
    with workspace() as (s, _):
        want = nullable_mixed()
        for name in CODECS:
            df = komira.read_orc(fixture(lib_dir, name), session=s)
            assert df.columns == ["id", "label", "nint", "nflt"], (name, df.columns)
            got = answer(df)
            assert got.schema.field("id").type == pa.int64(), (name, got.schema)
            assert got.schema.field("label").type in TEXT_TYPES, (name, got.schema)
            assert got.schema.field("nint").type == pa.int64(), (name, got.schema)
            assert got.schema.field("nflt").type == pa.float64(), (name, got.schema)
            same_columns(got, want, name)
        path = os.path.join(lib_dir, "orc", "pyarrow_multistripe_nullable.orc")
        got = answer(komira.read_orc(path, session=s))
        assert got.schema.field("flag").type == pa.bool_(), got.schema
        same_columns(got, multistripe(), "multistripe")


def test_columns_keeps_the_file_order(lib_dir):
    """`columns=` in another order than the file's answers the file's order; a missing name is a KeyError."""
    with workspace() as (s, _):
        path = fixture(lib_dir, "codec_zstd")
        want = nullable_mixed()
        got = answer(komira.read_orc(path, ["nflt", "id"], session=s))
        same_columns(got, {"id": want["id"], "nflt": want["nflt"]}, "two columns")
        got = answer(komira.read_orc(path, columns=("nint", "label", "id"), session=s))
        same_columns(got, {"id": want["id"], "label": want["label"], "nint": want["nint"]}, "three columns")
        e = raised(lambda: komira.read_orc(path, ["id", "nope"], session=s))
        assert type(e) is KeyError, repr(e)
        assert e.args[0] == "no column named 'nope' in this frame; the frame's columns are: id, label, nint, nflt", e


def test_a_filter_and_an_aggregate(lib_dir):
    """A filter and an aggregate over a file equal the generator's rules."""
    with workspace() as (s, _):
        df = komira.read_orc(fixture(lib_dir, "codec_lz4"), session=s)
        want = nullable_mixed()
        kept = answer(df[df["nint"] > 11000])
        ids = [i for i, n in enumerate(want["nint"]) if n is not None and n > 11000]
        assert kept.column("id").to_pylist() == ids, kept.column("id").to_pylist()
        total = df.agg(total=("nint", "sum"), rows=("id", "count")).materialize().to_arrow().to_pylist()
        assert total == [{"total": sum(n for n in want["nint"] if n is not None), "rows": 1200}], total


def test_the_other_column_types_read_as_pyarrow_reads_them(lib_dir):
    """int8, int16, int32, float32 and date32 columns pyarrow wrote read at their types and values."""
    with workspace() as (s, work):
        table = pa.table(
            {
                "id": pa.array([0, 1, 2, 3], pa.int64()),
                "i8": pa.array([-128, 0, None, 127], pa.int8()),
                "i16": pa.array([-32768, None, 1, 32767], pa.int16()),
                "i32": pa.array([None, -(2**31), 2, 2**31 - 1], pa.int32()),
                "f32": pa.array([-1.5, 0.25, 3.0, None], pa.float32()),
                "d": pa.array([-1, 0, 19000, None], pa.date32()),
            }
        )
        path = os.path.join(work, "types.orc")
        orc.write_table(table, path)
        got = answer(komira.read_orc(path, session=s))
        want = orc.read_table(path)
        assert got.column_names == want.column_names, got.column_names
        assert [f.type for f in got.schema] == [f.type for f in want.schema], (got.schema, want.schema)
        assert got.to_pylist() == want.to_pylist(), got.to_pylist()


def test_the_plan_carries_the_binding_the_library_answers(lib_dir):
    """The frame's plan scans the very binding komira_orc_binding answers for the file."""
    with workspace() as (s, _):
        path = fixture(lib_dir, "codec_zlib")
        df = komira.read_orc(path, session=s)
        plan = pb.WirePlanEnvelope.FromString(df._plan_bytes()).plan
        assert plan.WhichOneof("node") == "scan", plan.WhichOneof("node")
        # The plan holds the library's bytes parsed into a message, which
        # re-serializes in Python protobuf's field order, so the two are
        # compared as messages.
        answered = pb.WireScanBinding.FromString(_native.load().orc_binding(s._ctx, path))
        assert plan.scan.source.binding == answered, (plan.scan.source.binding, answered)
        assert plan.scan.source.binding.kind_name == "komira.orc", plan.scan.source.binding.kind_name


def test_refusals_at_the_reader(lib_dir):
    """A missing, an empty and a non-ORC file, a timestamp column and a glob are refused with the engine's message."""
    with workspace() as (s, work):
        missing = os.path.join(work, "missing.orc")
        empty = os.path.join(work, "empty.orc")
        with open(empty, "wb"):
            pass
        parquet = os.path.join(lib_dir, "two_columns.parquet")
        for path in (missing, empty, parquet):
            e = raised(lambda: komira.read_orc(path, session=s))
            assert type(e) is BindError, repr(e)
            assert (e.status, e.step, e.code) == (-3, "bind", "SQL_BIND_ERROR"), (e.status, e.step, e.code)
            assert str(e).startswith(FOOTER.format(path)) and len(str(e)) > len(FOOTER.format(path)), str(e)
            assert str(e) == _native.load().last_error(s._ctx), str(e)

        stamps = os.path.join(work, "stamps.orc")
        orc.write_table(pa.table({"t": pa.array([0, 1], pa.timestamp("ns"))}), stamps)
        e = raised(lambda: komira.read_orc(stamps, session=s))
        assert type(e) is UnsupportedOperation and e.code == "SQL_NOT_SUPPORTED", repr(e)
        assert str(e).startswith("SQL not supported: read_orc('{}'): column 't' is ".format(stamps)), str(e)
        assert str(e).endswith("; read_orc reads {} columns".format(TYPES_READ)), str(e)

        glob = os.path.join(work, "*.orc")
        e = raised(lambda: komira.read_orc(glob, session=s))
        assert type(e) is UnsupportedOperation and e.code == "SQL_NOT_SUPPORTED", repr(e)
        assert str(e) == "SQL not supported: read_orc('{}') names a glob; read_orc reads one file. Name the file.".format(
            glob
        ), str(e)

        # The session answers after every refusal.
        got = answer(komira.read_orc(fixture(lib_dir, "mixed"), ["id"], session=s))
        assert got.column("id").to_pylist() == list(range(1200))


TESTS = [
    test_each_pyarrow_fixture_reads_by_value,
    test_columns_keeps_the_file_order,
    test_a_filter_and_an_aggregate,
    test_the_other_column_types_read_as_pyarrow_reads_them,
    test_the_plan_carries_the_binding_the_library_answers,
    test_refusals_at_the_reader,
]


def main(args):
    # Absolute, since the paths the rule passes are relative to where the
    # action started.
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1015, komira.abi_version()
    for test in TESTS:
        test(lib_dir)
        print("ok", test.__name__)
    print("read_orc: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
