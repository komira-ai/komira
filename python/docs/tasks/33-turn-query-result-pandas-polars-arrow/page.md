# How do I turn a query result into pandas, polars or Arrow?

Every query ends in a `Result`: `to_arrow()` gives a `pyarrow.Table`, `to_pandas()` a pandas `DataFrame` and `to_polars()` a polars `DataFrame`, from SQL (`s.sql(...)`), from a pandas-shaped frame (`.materialize()`) and from a polars-shaped one (`.collect()`).

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Arrow is built in: the program needs only komira, pyarrow and protobuf, so `to_arrow()`, `to_reader()` and `pa.table(result)` always work. `table.to_pylist()` gives plain Python dicts.
- pandas and polars are optional. komira imports one only when you call `to_pandas()` or `to_polars()`, and without it that call raises `ImportError` naming what to install (`pip install pandas`, `pip install polars`) and leaves the result unread. The check that runs this page has neither, so the calls below are shown but not run.

```python ignore (needs pandas and polars, which the check does not install)
with komira.Session() as s:
    s.register_csv("orders", "orders.csv")
    pdf = s.sql(QUERY).to_pandas()  # a pandas.DataFrame, via pyarrow's Table.to_pandas()
    pldf = s.sql(QUERY).to_polars()  # a polars.DataFrame, via polars.from_arrow

pdf = df.materialize().to_pandas()  # from the pandas-shaped frame
pldf = lf.collect().to_polars()  # from the polars-shaped frame
```

- `to_pandas()` uses pyarrow's default dtype mapping, so a column with NULLs becomes float or object, as it does for any Arrow table. To keep Arrow's types, call `to_arrow().to_pandas(types_mapper=pandas.ArrowDtype)`.
- A frame has no `to_pandas()` or `to_arrow()` of its own: it is a plan, not rows. Run it with `materialize()` (pandas-shaped) or `collect()` (polars-shaped) first.
- A `Result` is read once, by whichever of `to_arrow`, `to_reader`, `to_pandas`, `to_polars` or `pa.table(result)` comes first; run the query again to read it again. `pa.table(result)` and polars or DuckDB reading a `Result` directly use the Arrow PyCapsule stream; they refuse a requested schema rather than cast.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, `sort_values` or `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37, works)
