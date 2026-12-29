# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Read the file into a frame with `komira.read_csv` or `komira.read_parquet`, and write the query as the frame's verbs: `groupby(...).agg(...)` for `GROUP BY`, a boolean filter for `WHERE`, `merge` for a join and `sort_values` for `ORDER BY`. A frame is itself a query, so you keep building on it.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.read_csv(path)` and `komira.read_parquet(path)` read a file into a frame; `read_parquet` also takes a glob or a directory, and `komira.read_json(path, lines=True)` reads newline-delimited JSON. The reader reads the file's column names and types when you call it, so a missing file or a glob that matches nothing fails there; the rows are read when the frame runs, at `materialize()`.
- `groupby(key).agg(name=(column, func))` names each output column: `"size"` counts rows, `"max"` keeps the column's type and `"mean"` of an integer column answers a float, as in expected_output.txt. `groupby` sorts the groups by their keys.
- `merge(other, on=key)` is an inner join; `how="left"`, `"right"`, `"outer"` and `"cross"` are the others. A join promises no row order, so the example sorts by `id`.
- A filtered or joined frame is a frame: `big = sales[sales["amount"] > 100]` is a query you can select from, filter again or join, as a SQL view would be.
- A frame is made by a reader, so an Arrow table or a pandas DataFrame in memory is not read into a komira frame: `komira.DataFrame(...)` raises `TypeError`. Write it to a file first, as the example writes `targets` to `targets.parquet` with `pyarrow.parquet.write_table`.
- Parquet objects on `s3://`, Google Cloud Storage and Azure Blob are read with `komira.read_parquet(komira.files(...))` ([rank 31](../31-read-parquet-csv-files-s3/page.md)); a bare URL and `https://` are not read yet: komira-ai/komira#2337 and komira-ai/komira#2345.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10, works)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4, works)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
