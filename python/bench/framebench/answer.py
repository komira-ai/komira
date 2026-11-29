"""Each library's answer to a task, in one canonical form, and its digest:
two libraries gave the same answer when their digests are equal.

`to_arrow(library, result)` is a library's answer as a `pyarrow.Table`;
`canonical(table, task)` is that table as the task's answer: exactly the
task's columns (by name; a missing or extra column raises `WrongAnswer`
naming it), in the task's order, each cast to the task's type (a pandas
datetime becomes a date32, an int32 an int64, a large or view string a
string), every float rounded to four decimals (every float of the data and of
every answer is a whole number of cents, so this removes only the last bits a
different summation order or float parser leaves) with -0.0 made 0.0, and, for
an unordered task, the rows in the order of the task's key.

`digest(table, task)` is the SHA-256 of the canonical answer `table` of
`task`: the task's column names and types, its row count, and then, slice by slice of `DIGEST_ROWS` rows, every
column's values (little-endian integers and floats, date32 as int32 days, a
string column as its offsets from zero and its bytes) and, for a column with
NULLs, where they are.
"""

import hashlib

import numpy as np
import pyarrow as pa
import pyarrow.compute as pc

DIGEST_ROWS = 1 << 20
DECIMALS = 4

_ARROW = {
    "date32": pa.date32(),
    "float64": pa.float64(),
    "int64": pa.int64(),
    "string": pa.string(),
}


class WrongAnswer(Exception):
    """An answer without the task's columns, or one that cannot take their
    types."""


def to_arrow(library, result):
    """The `pyarrow.Table` of `library`'s answer `result`: a pandas DataFrame
    without its index, a polars DataFrame's own Arrow table, or komira's
    table as it is."""
    if library == "pandas":
        return pa.Table.from_pandas(result, preserve_index=False)
    if library == "polars":
        return result.to_arrow()
    if library == "komira":
        return result
    raise ValueError("no library {}".format(library))


def _cast(column, name, kind):
    want = _ARROW[kind]
    col = column
    if pa.types.is_dictionary(col.type):
        col = col.cast(col.type.value_type)
    if kind == "date32" and pa.types.is_timestamp(col.type):
        col = col.cast(pa.date32())
    try:
        col = col.cast(want)
    except (pa.ArrowInvalid, pa.ArrowNotImplementedError) as e:
        raise WrongAnswer("column {} of type {} is not a {}: {}".format(name, column.type, kind, e)) from None
    if kind == "float64":
        values = np.round(col.to_numpy(), DECIMALS) + 0.0
        col = pa.chunked_array([pa.array(values, mask=pc.is_null(col).to_numpy(zero_copy_only=False))], pa.float64())
    return col


def is_sorted(table, key):
    """Whether the rows of `table` are in ascending order of the int64
    columns `key`."""
    if table.num_rows < 2:
        return True
    cols = [table.column(k).to_numpy() for k in key]
    ok = np.ones(table.num_rows - 1, dtype=bool)
    for a in reversed(cols):
        ok = (a[:-1] < a[1:]) | ((a[:-1] == a[1:]) & ok)
    return bool(ok.all())


def canonical(table, task):
    """`table` as `task`'s answer (the module's doc says how), or
    `WrongAnswer`."""
    names = [n for n, _ in task.answer]
    got = list(table.column_names)
    missing = [n for n in names if n not in got]
    extra = [n for n in got if n not in names]
    if missing or extra or len(got) != len(set(got)):
        raise WrongAnswer("the answer's columns are {}, the task's are {}".format(got, names))
    cols = [_cast(table.column(n), n, kind) for n, kind in task.answer]
    out = pa.Table.from_arrays(cols, names=names)
    if not task.ordered and not is_sorted(out, task.key):
        out = out.sort_by([(k, "ascending") for k in task.key])
    return out


def _values(h, arr, kind):
    if arr.null_count:
        h.update(b"N")
        h.update(pc.is_null(arr).to_numpy(zero_copy_only=False).tobytes())
        arr = pc.fill_null(arr, "" if kind == "string" else 0)
    else:
        h.update(b"V")
    if kind == "string":
        arr = arr.cast(pa.large_string())
        offsets = np.frombuffer(arr.buffers()[1], dtype="<i8", count=len(arr) + 1, offset=arr.offset * 8)
        start, stop = int(offsets[0]), int(offsets[-1])
        h.update((offsets - start).astype("<i8").tobytes())
        if stop > start:
            h.update(memoryview(arr.buffers()[2].slice(start, stop - start)))
        return
    if kind == "date32":
        arr = arr.cast(pa.int32())
    dtype = {"date32": "<i4", "float64": "<f8", "int64": "<i8"}[kind]
    h.update(arr.to_numpy(zero_copy_only=False).astype(dtype).tobytes())


def digest(table, task):
    """The SHA-256, in hex, of the canonical answer `table` of `task`."""
    h = hashlib.sha256()
    h.update(repr([(n, k) for n, k in task.answer]).encode())
    h.update(str(table.num_rows).encode() + b"\n")
    for start in range(0, table.num_rows, DIGEST_ROWS):
        part = table.slice(start, DIGEST_ROWS)
        for (name, kind) in task.answer:
            _values(h, part.column(name).combine_chunks(), kind)
    return h.hexdigest()
