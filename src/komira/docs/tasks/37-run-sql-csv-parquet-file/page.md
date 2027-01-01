# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Open each file as a frame with `scan_csv` or `scan_parquet`, and write the query as the frame's verbs: `group_by(...).agg(...)` for `GROUP BY`, `filter` for `WHERE`, `join` for a join, `select` for the columns and `sort` for `ORDER BY`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text. Each part of a SQL query has its verb, and a frame is itself a query, so you keep building on it as on a view.
- `scan_csv` and `scan_parquet` read nothing until `collect()` runs the frame; the column names and types come from the file. The example writes its Parquet file from a CSV file with `sink_parquet`.
- `agg` takes several aggregates, each named with `alias`: `komira.len()` counts rows, `max` keeps the column's type and `mean` of an integer column is a float.
- `join(goals, on="region")` is an inner join; `how="left"`, `"right"`, `"full"`, `"semi"`, `"anti"` and `"cross"` are the others. A filter after the join compares columns of both files.
- The Mojo package has no frame made from values in memory: write the rows to a file first, as the example writes `targets.csv`.
- Rows come in no promised order unless the frame sorts them, so a frame that prints more than one row ends in `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
