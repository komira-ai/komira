# komira, pandas and polars on common tasks

A benchmark of the published komira wheel against pandas and polars on seven
of the [common tasks](../../docs/tasks/README.md), run on the build farm. It
writes one results file, [`results.json`](results.json), which the site's
performance chart reads. The numbers in it come from a farm run of this
harness; none are written by hand, and the unit test refuses a results file
that a different harness made.

## What is measured

| task | catalogue entry | the answer |
|---|---|---|
| `groupby_sum` | [group-by-column-and-sum](../docs/tasks/4-group-by-column-and-sum/page.md) | the total `l_extendedprice` of each `l_suppkey` |
| `filter_project` | [select-columns-filter-rows](../docs/tasks/2-select-columns-filter-rows/page.md) | four columns of the lines shipped by `AIR` with a quantity below 24 |
| `join` | [join-two-tables-on-key](../docs/tasks/10-join-two-tables-on-key/page.md) | each line with its order's customer and date (inner join on the order key) |
| `read_csv` | [read-csv-file](../docs/tasks/1-read-csv-file/page.md) | the lineitem table read from its CSV file |
| `read_parquet` | [read-parquet-file](../docs/tasks/15-read-parquet-file/page.md) | the lineitem table read from its Parquet file |
| `sort` | [sort-rows-by-columns](../docs/tasks/8-sort-rows-by-columns/page.md) | the lineitem table sorted by `l_extendedprice` descending, then by its key |
| `topn_per_group` | [get-top-n-rows-per-group](../docs/tasks/47-get-top-n-rows-per-group/page.md) | the three lines of highest `l_extendedprice` of each `l_suppkey` |

Each task runs at 1M, 10M and 100M lineitem rows. The task list, the row
counts, the seed and the number of runs are fixed in [`defs.bzl`](defs.bzl)
and [`framebench/tasks.py`](framebench/tasks.py), and the unit test holds the
two equal. Each library's code for each task is in `framebench/tasks.py`:
pandas is eager, polars runs a lazy query over its DataFrame, and komira runs
one SQL statement on a `komira.Session`.

**The data.** [`framebench/data.py`](framebench/data.py) draws a
lineitem-shaped table (nine columns) and its orders table (one row per four
lines) from seed 7 with numpy's PCG64 generator, and writes them as Parquet
and CSV. The shape follows TPC-H's lineitem loosely; it is not TPC-H data,
and no number here is comparable to published TPC-H results.

**The answers.** Every library's answer to a task is turned into one
canonical table (the task's columns and types, floats at four decimals, an
unordered answer in key order) and hashed
([`framebench/answer.py`](framebench/answer.py)). The results say, for each
library, whether its answer agrees with another library's
(`answer_agrees`), and for each task and size whether all three agree
(`parts[].answers_equal`). The integration test also holds all three to an
answer pyarrow computes on its own.

**The method.** For each task, size and library, one build action (a
*part*) writes the data from the seed, then runs the library in a process of
its own ([`framebench/run.py`](framebench/run.py),
[`framebench/measure.py`](framebench/measure.py)). The three parts of a task
and size write the same bytes, and the merge refuses them when a file's
SHA-256 or size differs. In the library's process:

1. the library is imported and the task's input tables are read from
   Parquet into its memory (a pandas or polars DataFrame, a table registered
   in komira's Session); this is not timed by the runs (`load_s`);
2. the task runs once: the cold run (`cold_s`), and its answer is checked;
3. the task runs `method.runs` more times: the warm runs (`runs_s`), and
   `median_s` is their median.

A run is timed from the call to the library to its materialized answer: a
pandas or polars DataFrame, or komira's answer read whole into a
`pyarrow.Table`. Memory is the peak resident set of the process during the
cold run (`peak_rss_bytes`, the input tables included) and during the warm
runs (`peak_rss_warm_bytes`). Threads: komira's Session is given the CPUs the
process may use; polars sizes its own pool from them; pandas runs its
operations on one thread, and reads Parquet with pyarrow's pool
(`threads.io_threads`). A library that raises, is killed (for example by the
out-of-memory killer) or runs past the time limit is a result too: its
`status` and `error` say so, and the run goes on. A part may take
`method.timeout_s` seconds, writing the data included: the farm's executor
stops an action at 3600 s, so a part ends within that limit by itself and a
library still running then is `timed_out`.

Each part records the machine it ran on (`parts[].probes`, by library: CPU model,
logical CPUs and physical cores, the CPUs and the cgroup's CPU quota the
process had, memory, the disk's file system and size, the OS and kernel, the
load average) and `machines` lists the distinct machines. The parts run one
after another, never two at once, but the farm decides which machine runs
each, and other builds may share it: `parts[].same_machine` says whether the
three libraries of a task and size ran on machines of one description, and
`loadavg_before` and `loadavg_after` of each result show the load.

## Running it again

The run is the package [`run/`](run/BUCK): one target per task and size,
`<task>_<size>_<library>`, each taking the one before it as an input so they
run one at a time, and `:results`, which merges them. It takes hours and is never part of
the pull request's check.

1. Write a new run name into [`run/run_id`](run/run_id): it is an input of
   every part, so a new name runs them all again (an unchanged one is served
   from the cache, with the numbers of the run that made them).
2. Build the results on the farm:

   ```sh
   ./buck2 build komira//python/bench/run:results --show-output
   ```

3. Copy the file it shows over `python/bench/results.json`, and build
   `komira//python/bench:framebench_test`, which holds the file to this
   harness.

A change to any `.py` file of the harness changes `harness_sha256`, so
`framebench_test` fails until the benchmark is run again and its results
committed.

## The results file

`results.json` (format 1) holds:

- `run_id`, `seed`, `sizes`, `libraries`, `harness_sha256`;
- `versions`: each library's version, and Python's, numpy's and pyarrow's;
- `method`: how the numbers were measured, in words, with `runs`,
  `warmup_runs` and `timeout_s`;
- `tasks`: each task's id, catalogue entry, question and answer columns;
- `machines`: the distinct machines the parts ran on;
- `results`: one entry per size, task and library, in that order, each with
  `status` (`ok`, `failed`, `killed` or `timed_out`), `machine` (an index of
  `machines`), `loadavg_before` and `loadavg_after` and, when `ok`: `cold_s`, `runs_s`, `median_s`, `min_s`,
  `max_s`, `load_s`, `peak_rss_bytes`, `peak_rss_warm_bytes`, `peak_scope`
  (`task`, or `process` when the kernel could not reset the peak),
  `rss_after_load_bytes`, `threads`, `answer_rows`, `answer_sha256` and
  `answer_agrees`; otherwise `error`;
- `parts`: one entry per size and task: `answers_equal`, the data `files`
  (SHA-256, bytes and, by library, the seconds it took to write each),
  `machines` (each library's index of `machines`), `same_machine`, and each
  library's machine probe (`probes`).

## Tests

- `framebench_test` ([`tests/test_framebench.py`](tests/test_framebench.py)):
  the harness with a clock, memory reader, children and machine of the
  test's own, the task list against `defs.bzl` and the catalogue, and the
  committed results file against this harness.
- `framebench_integration`
  ([`tests/test_framebench_integration.py`](tests/test_framebench_integration.py)):
  a part of every task at 3000 rows through `bench_main.py` and real child
  processes, every answer held to pyarrow's, a part of one library, and how
  a child that raises, is killed or outlives its limit is recorded.
