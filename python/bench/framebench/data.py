"""The benchmark's data: a lineitem-shaped table and its orders table, drawn
from a seed with numpy's PCG64 generator and written as Parquet and CSV.

The shape follows TPC-H's lineitem and orders loosely (the column names and
the four lines per order); it is this generator's own data, not TPC-H data,
and no number measured on it is comparable to published TPC-H results.

`lineitem` has `rows` rows, in the order of its key (`l_orderkey`,
`l_linenumber`): row `i` is line `i % 4 + 1` of order `i // 4 + 1`.

| column | type | values |
|---|---|---|
| `l_orderkey` | int64 | `i // 4 + 1` |
| `l_linenumber` | int32 | `i % 4 + 1` |
| `l_suppkey` | int64 | uniform in 1 .. `suppliers(rows)` |
| `l_quantity` | float64 | a whole number, uniform in 1 .. 50 |
| `l_extendedprice` | float64 | `l_quantity` times a price uniform in 900.00 .. 2000.00, in cents |
| `l_discount` | float64 | uniform in 0.00 .. 0.10, in hundredths |
| `l_returnflag` | string | one of `RETURN_FLAGS` |
| `l_shipmode` | string | one of `SHIP_MODES` |
| `l_shipdate` | date32 | uniform over `DAYS` days from `FIRST_DAY` |

`orders` has one row per order, `orders_count(rows)` rows, in key order:

| column | type | values |
|---|---|---|
| `o_orderkey` | int64 | 1 .. `orders_count(rows)` |
| `o_custkey` | int64 | uniform in 1 .. `customers(rows)` |
| `o_orderdate` | date32 | uniform over `DAYS` days from `FIRST_DAY` |
| `o_orderpriority` | string | one of `PRIORITIES` |
| `o_totalprice` | float64 | uniform in 1000.00 .. 500000.00, in cents |

No value is NULL, and every float is a whole number of cents, so every answer
of the tasks is exact at four decimal places (answer.py).

The rows are drawn in chunks of `CHUNK_ROWS`: chunk `c` of table `t` (0 for
lineitem, 1 for orders) draws from `numpy.random.default_rng([seed, t, c])`,
so a table's bytes depend on the seed, its row count and the pinned numpy
alone, and the generator holds one chunk in memory at a time. A Parquet file
holds one row group per chunk (pyarrow's defaults otherwise: snappy, the
format version pyarrow writes); a CSV file has a header line, ISO dates and
pyarrow's shortest round-trip floats.
"""

import datetime
import hashlib

import numpy as np
import pyarrow as pa
import pyarrow.csv as pacsv
import pyarrow.parquet as pq

CHUNK_ROWS = 1 << 20
LINES_PER_ORDER = 4
FIRST_DAY = datetime.date(2026, 9, 1)
DAYS = 2557
RETURN_FLAGS = ("A", "N", "R")
SHIP_MODES = ("AIR", "FOB", "MAIL", "RAIL", "REG AIR", "SHIP", "TRUCK")
PRIORITIES = ("1-URGENT", "2-HIGH", "3-MEDIUM", "4-NOT SPECIFIED", "5-LOW")

LINEITEM = pa.schema([
    ("l_orderkey", pa.int64()),
    ("l_linenumber", pa.int32()),
    ("l_suppkey", pa.int64()),
    ("l_quantity", pa.float64()),
    ("l_extendedprice", pa.float64()),
    ("l_discount", pa.float64()),
    ("l_returnflag", pa.string()),
    ("l_shipmode", pa.string()),
    ("l_shipdate", pa.date32()),
])

ORDERS = pa.schema([
    ("o_orderkey", pa.int64()),
    ("o_custkey", pa.int64()),
    ("o_orderdate", pa.date32()),
    ("o_orderpriority", pa.string()),
    ("o_totalprice", pa.float64()),
])

# The files a task can read, by name: (table, format).
FILES = {
    "lineitem.csv": ("lineitem", "csv"),
    "lineitem.parquet": ("lineitem", "parquet"),
    "orders.parquet": ("orders", "parquet"),
}

# Days from the Unix epoch to FIRST_DAY: a date32 value counts days from it.
_EPOCH_DAY = FIRST_DAY.toordinal() - datetime.datetime.fromtimestamp(0, datetime.timezone.utc).date().toordinal()


def suppliers(rows):
    """The number of distinct `l_suppkey` values: one per 600 lines, as in
    TPC-H's shape, and at least 10."""
    return max(10, rows // 600)


def orders_count(rows):
    """The number of orders `rows` lines make, four lines each."""
    return -(-rows // LINES_PER_ORDER)


def customers(rows):
    """The number of distinct `o_custkey` values: one per ten orders, at
    least 10."""
    return max(10, orders_count(rows) // 10)


def _rng(seed, table, chunk):
    return np.random.default_rng([seed, table, chunk])


def _pick(rng, values, n):
    idx = pa.array(rng.integers(0, len(values), n, dtype=np.int32))
    return pa.DictionaryArray.from_arrays(idx, pa.array(values, pa.string())).dictionary_decode()


def _dates(rng, n):
    days = rng.integers(0, DAYS, n, dtype=np.int32) + np.int32(_EPOCH_DAY)
    return pa.array(days, pa.int32()).cast(pa.date32())


def lineitem_chunk(seed, rows, chunk):
    """Rows `chunk * CHUNK_ROWS` up to `rows` (at most `CHUNK_ROWS` of them)
    of the lineitem table of `rows` rows, as a `pyarrow.Table`."""
    start = chunk * CHUNK_ROWS
    stop = min(rows, start + CHUNK_ROWS)
    if start >= stop:
        raise ValueError("lineitem of {} rows has no chunk {}".format(rows, chunk))
    n = stop - start
    rng = _rng(seed, 0, chunk)
    i = np.arange(start, stop, dtype=np.int64)
    quantity = rng.integers(1, 51, n, dtype=np.int64)
    unit_cents = rng.integers(90000, 200001, n, dtype=np.int64)
    discount = rng.integers(0, 11, n, dtype=np.int64)
    return pa.Table.from_arrays(
        [
            pa.array(i // LINES_PER_ORDER + 1),
            pa.array((i % LINES_PER_ORDER + 1).astype(np.int32)),
            pa.array(rng.integers(1, suppliers(rows) + 1, n, dtype=np.int64)),
            pa.array(quantity.astype(np.float64)),
            pa.array((quantity * unit_cents) / 100.0),
            pa.array(discount / 100.0),
            _pick(rng, RETURN_FLAGS, n),
            _pick(rng, SHIP_MODES, n),
            _dates(rng, n),
        ],
        schema=LINEITEM,
    )


def orders_chunk(seed, rows, chunk):
    """Orders `chunk * CHUNK_ROWS` up to `orders_count(rows)` of the orders
    table of a lineitem of `rows` rows, as a `pyarrow.Table`."""
    total = orders_count(rows)
    start = chunk * CHUNK_ROWS
    stop = min(total, start + CHUNK_ROWS)
    if start >= stop:
        raise ValueError("orders of {} rows has no chunk {}".format(total, chunk))
    n = stop - start
    rng = _rng(seed, 1, chunk)
    return pa.Table.from_arrays(
        [
            pa.array(np.arange(start, stop, dtype=np.int64) + 1),
            pa.array(rng.integers(1, customers(rows) + 1, n, dtype=np.int64)),
            _dates(rng, n),
            _pick(rng, PRIORITIES, n),
            pa.array(rng.integers(100000, 50000001, n, dtype=np.int64) / 100.0),
        ],
        schema=ORDERS,
    )


def chunks(table, seed, rows):
    """Every chunk of `table` ("lineitem" or "orders") for `rows` lineitem
    rows, in order."""
    if table == "lineitem":
        total, make = rows, lineitem_chunk
    elif table == "orders":
        total, make = orders_count(rows), orders_chunk
    else:
        raise ValueError("no table {}".format(table))
    for c in range(-(-total // CHUNK_ROWS)):
        yield make(seed, rows, c)


def _schema(table):
    return LINEITEM if table == "lineitem" else ORDERS


def write(path, name, seed, rows):
    """Writes the file `name` (a key of `FILES`) of the data of `rows`
    lineitem rows and `seed` to `path`."""
    if name not in FILES:
        raise ValueError("no data file {}; the files are {}".format(name, ", ".join(sorted(FILES))))
    table, fmt = FILES[name]
    schema = _schema(table)
    if fmt == "parquet":
        with pq.ParquetWriter(path, schema) as w:
            for t in chunks(table, seed, rows):
                w.write_table(t, row_group_size=CHUNK_ROWS)
    else:
        with pacsv.CSVWriter(path, schema) as w:
            for t in chunks(table, seed, rows):
                w.write_table(t)


def sha256_file(path):
    """The SHA-256 of the file at `path`, in hex, and its size in bytes."""
    h = hashlib.sha256()
    size = 0
    with open(path, "rb") as f:
        while True:
            block = f.read(1 << 23)
            if not block:
                break
            h.update(block)
            size += len(block)
    return h.hexdigest(), size
