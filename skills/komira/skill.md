# komira

komira is an open source query engine for data on your own machine. It reads CSV and Parquet files,
runs SQL over them, and gives the answer as an Arrow table, which pyarrow, pandas and polars read. It
also has frames shaped like pandas and like polars, which run in the same engine.

Write a task in Python first: the Python package is the one this skill covers. komira has two SDKs
whose examples pass in the repository's check today: Python (the package `komira` on PyPI) and
TypeScript (a package built in the repository, which this skill does not cover). It has no Mojo SDK
whose examples pass yet.

## Install

komira needs CPython 3.11, 3.12, 3.13 or 3.14 on Linux x86_64 (glibc 2.35 or newer, an x86-64-v3 CPU:
AVX2, BMI2 and FMA) or on macOS 11 or newer on Apple silicon. In a new virtual environment, run
`pip install komira`; pip installs pyarrow and protobuf with it. komira needs no Mojo installation and
no server.

## How to run a task

A task is a short Python program: read the files, say what to compute, and read the answer. There are
three ways to say what to compute, and all three run in the same engine:

- **SQL.** Open a `komira.Session()`, register each file as a table (`register_csv`,
  `register_parquet`), or name the file in `FROM`, and call `sql(...)`. The answer is a `Result`;
  `to_arrow()` reads it as a pyarrow Table, and `to_reader()` reads it batch by batch.
- **pandas-shaped frames.** `komira.read_csv` and `komira.read_parquet` return a frame with the
  pandas methods komira has (`df[...]`, `groupby`, `merge`, `sort_values`). Nothing runs until
  `materialize()`, which returns the same `Result`.
- **polars-shaped frames.** `komira.pl` has `scan_csv` and `scan_parquet`, and
  lazy frames with `filter`, `select`, `group_by`, `join` and `sort`. `collect()` runs the frame.

A join or a group-by has no row order: sort the answer before you compare or print it. A `Result` is
read once: reading it again raises `komira.KomiraError`. A query that uses something komira does not
support yet fails with an error that names it.

## Examples

Each example below is a whole program that komira's check runs against the built wheel, holding what
it prints to the expected output beside it, byte for byte. Start from the one closest to your task.

- Read a CSV file:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/example.py)
- Select columns and filter rows:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/2-select-columns-filter-rows/example.py)
- Add a computed column:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/3-add-computed-column/example.py)
- Group by a column and sum:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/4-group-by-column-and-sum/example.py)
- Sort rows by columns:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/8-sort-rows-by-columns/example.py)
- Join two tables on a key:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/10-join-two-tables-on-key/example.py)
- Write a table to a CSV file:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/11-write-table-csv-file/example.py)
- Read a Parquet file:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/15-read-parquet-file/example.py)
- Write a table to a Parquet file:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/27-write-table-parquet/example.py)
- Turn a query's answer into pandas, polars or Arrow:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/33-turn-query-result-pandas-polars-arrow/example.py)
- Left join, keeping the rows that do not match:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/36-left-join-keep-unmatched-rows/example.py)
- Run SQL on a CSV or Parquet file:
  [example.py](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/37-run-sql-csv-parquet-file/example.py)

The directory of each example also holds `expected_output.txt`, what the program prints, and
`page.md`, which says what komira does and does not do for that task. The same tasks, and more, are in
the repository under `python/docs/tasks/`, one directory per task.
