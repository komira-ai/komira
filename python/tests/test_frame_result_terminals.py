"""The answers of frames over Parquet files on the real libkomira, read as pyarrow:

- a groupby over a checked-in Parquet file (labels.parquet: 3000 rows in six
  row groups, `id` INT64 0 to 2999 and `label` cycling alpha, bravo,
  charlie, delta, echo) with named aggregates, sorted by label, is five
  groups of 600 with their lowest and highest id; a frame reduction over
  readings.parquet (`id` 1 to 5, `value` 10.5 to 50.5) is its one row; a
  filter that keeps nothing is no rows with the column's type;
- each terminal of `materialize()` reads it: to_arrow, to_reader and the
  PyCapsule interface;
- a result reads after its session was closed, after its session was
  collected without a close, and half read before the close; results never
  read are dropped after their session was freed, and one is left for the
  interpreter's exit, all without a crash.

    test_frame_result_terminals.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`, `<dir>/labels.parquet`
and `<dir>/readings.parquet` the two Parquet files.
"""

import gc
import os
import sys

import pyarrow as pa

import komira
from komira import _native

# A result left unread for the interpreter's exit to release.
_LEFT_AT_EXIT = []

LABEL_ROWS = [
    {"label": name, "n": 600, "lo": i, "hi": 2995 + i}
    for i, name in enumerate(["alpha", "bravo", "charlie", "delta", "echo"])
]

READING_ROWS = [{"n": 5, "total": 152.5, "lo": 1, "hi": 5}]


def labels_frame(session, path):
    return (
        komira.read_parquet(path, session=session)
        .groupby("label")
        .agg(n=("id", "size"), lo=("id", "min"), hi=("id", "max"))
        .sort_values("label")
    )


def readings_frame(session, path):
    return komira.read_parquet(path, session=session).agg(
        n=("id", "size"), total=("value", "sum"), lo=("id", "min"), hi=("id", "max")
    )


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 2000, komira.abi_version()
    labels = os.path.join(lib_dir, "labels.parquet")
    readings = os.path.join(lib_dir, "readings.parquet")

    def session():
        return komira.Session()

    with session() as s:
        # A groupby over the checked-in file.
        t = labels_frame(s, labels).materialize().to_arrow()
        assert t.schema.names == ["label", "n", "lo", "hi"], t.schema
        label = t.schema.field("label").type
        assert pa.types.is_string(label) or pa.types.is_large_string(label) or pa.types.is_string_view(label), label
        assert [t.schema.field(c).type for c in ("n", "lo", "hi")] == [pa.int64()] * 3, t.schema
        assert isinstance(t, pa.Table)
        assert t.to_pylist() == LABEL_ROWS, t.to_pylist()

        # A reduction, and a filter that keeps no row.
        t = readings_frame(s, readings).materialize().to_arrow()
        assert t.schema.field("total").type == pa.float64(), t.schema
        assert t.to_pylist() == READING_ROWS, t.to_pylist()
        frame = komira.read_parquet(readings, session=s)
        t = frame[frame["id"] > 5][["id"]].materialize().to_arrow()
        assert t.num_rows == 0 and t.schema.names == ["id"] and t.schema.field("id").type == pa.int64(), t

        # The other terminals.
        reader = labels_frame(s, labels).materialize().to_reader()
        assert isinstance(reader, pa.RecordBatchReader) and reader.schema.names == ["label", "n", "lo", "hi"]
        assert pa.Table.from_batches(list(reader), reader.schema).to_pylist() == LABEL_ROWS
        assert pa.RecordBatchReader.from_stream(readings_frame(s, readings).materialize()).read_all().to_pylist() == READING_ROWS
        assert pa.table(readings_frame(s, readings).materialize()).to_pylist() == READING_ROWS

    # A result read after its session was closed: the stream needs neither the
    # session nor its context.
    s = session()
    after_close = labels_frame(s, labels).materialize()
    half = labels_frame(s, labels).materialize().to_reader()
    first = half.read_next_batch()
    never_read = readings_frame(s, readings).materialize()
    s.close()
    assert after_close.to_arrow().to_pylist() == LABEL_ROWS
    rest = [first] + list(half)
    assert pa.Table.from_batches(rest, half.schema).to_pylist() == LABEL_ROWS
    del half, rest, first, never_read
    gc.collect()

    # A result read after its session was collected without a close.
    s = session()
    free = s._free
    collected = readings_frame(s, readings).materialize()
    unread = labels_frame(s, labels).materialize()
    del s
    gc.collect()
    assert not free.alive
    assert collected.to_arrow().to_pylist() == READING_ROWS
    del unread
    gc.collect()

    # A new session after all that runs, and one result stays unread for the
    # interpreter's exit, its session closed.
    with session() as s:
        assert labels_frame(s, labels).materialize().to_arrow().to_pylist() == LABEL_ROWS
        _LEFT_AT_EXIT.append(labels_frame(s, labels).materialize())
    print("frame result terminals: libkomira {} answers frames and their results outlive the session".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
