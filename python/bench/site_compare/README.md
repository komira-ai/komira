# site_compare

The comparison behind the Performance section of komira.dev
([docs/design/komira_dev.md](../../../docs/design/komira_dev.md)): five tasks
timed in komira, pandas and polars over one generated input. `results.tsv`
is its committed result, an input of the site build (`--results`).

## What it measures

Each task starts from files and ends with its answer in memory (for
`write_parquet`, in a file). The input is 5,000,000 rows of `orders`
(`order_id`, `region_id`, `qty`, `amount`, all integers) and a 50-row
`regions` table, generated from a fixed seed (`run.py`: `SEED`, `ROWS`) as one
CSV file and one Parquet file of each.

| Task | What each library does |
|---|---|
| `read_csv` | reads `orders.csv` whole |
| `filter` | reads `orders.parquet`, keeps `amount > 900 AND region_id <= 10`, three columns |
| `group_by_sum` | reads `orders.parquet`, sums `amount` for each `region_id` |
| `join` | reads `orders.parquet` and `regions.parquet`, inner join on `region_id`, three columns |
| `write_parquet` | reads `orders.parquet` and writes it to a new Parquet file |

komira runs through its SQL `Session` API (`register_parquet`, then `sql`;
`COPY ... TO ... (FORMAT parquet)` for the write), because that is the form
that runs every task today. pandas uses `read_csv`, `read_parquet`, `merge`,
`groupby` and `to_parquet`; polars uses its lazy `scan_parquet` and `collect`
(eager `read_csv`, `read_parquet` and `write_parquet` where the task is a read
or a write).

## Method

1. The three libraries run each task once. The three answers must be equal,
   row for row after sorting by every column, with integer columns as int64
   (`compare_lib.canonical`); for `write_parquet` the written files are read
   back and compared. A difference fails the run with a message naming the task
   and the library, for example `join: pandas differs from komira: 1 rows are
   not 2`. No number is written from a run whose answers differ.
2. Each task is then timed 5 times in each library, one library after the
   other, with a garbage collection before each run. `median_ms`, `min_ms` and
   `max_ms` are the milliseconds of those runs.

The run is hermetic: the hermetic CPython 3.13 with the pinned pandas, polars,
numpy and pyarrow and the Linux komira wheel built from this commit, no
network.

## The command

```
./buck2 build //python/bench/site_compare:run --show-output
```

prints the path of `results.tsv`; copy it here. The target is not in the pull
request's check (`tools/build/ci/rules.bzl`, row of `EXCLUDED`): it is a
measurement. The pull request holds the answer check, the statistics and the
text of `results.tsv` by `//python/bench/site_compare:compare_lib_test`, which
times nothing.

## results.tsv

Header lines `# <key>: <value>` for `cpu`, `cores`, `memory`, `os`, `python`,
`komira`, `pandas`, `polars`, `rows` and `date`, then the line
`task`, `library`, `median_ms`, `min_ms`, `max_ms`, `runs` (tab separated) and
one row for each task and library. The header records the machine the run
happened on (the CPU model, the logical cores, the memory, the operating
system) and the versions. The build farm's workers are shared, so the
numbers show the order of magnitude and not a quiet-machine record; the
`komira` version is that of an unstamped build of the wheel (`0.0.0`).

## Tasks left out

None: every library does every task today and the answers are equal. The
numbers are what the run gave, including the tasks where komira is behind
(`read_csv`). One limit of the SQL form: `CAST(SUM(...) AS BIGINT)` is refused
(`scalar function 'cast as' applied to an aggregate result`), so
`group_by_sum` answers the engine's own sum type, which `canonical` reads as an
integer.
