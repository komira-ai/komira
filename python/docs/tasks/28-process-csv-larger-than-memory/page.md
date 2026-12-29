# How do I process a CSV that does not fit in memory?

Read the file into a lazy frame and ask for the answer: the filter and the group-by run in the engine and only the small answer reaches Python, and a big answer is read batch by batch with `materialize().to_reader()`. Memory use on a file larger than memory was not measured here.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.read_csv` does not load the file: it reads the start of it to infer the columns, and every run of the frame reads the file again. Put the filter and the aggregate in the frame, so that only the answer reaches Python.
- `materialize()` runs the frame and gives its answer, read once: `to_arrow()` and `to_pandas()` hold the whole answer in memory, and `to_reader()` gives a `pyarrow.RecordBatchReader` to read it batch by batch.
- `komira.Session(memory_limit=<bytes>)` caps the memory the operators of one query may hold; pass the session to `read_csv(path, session=s)` so the frame runs there.
- The loop pandas spells `pd.read_csv(path, chunksize=n)` is not there: `komira.read_csv` refuses `chunksize` and `iterator=True` by name, since chunked reading waits for the engine to hand out batches as it makes them (komira-ai/komira#2369). `probe_chunksize.py` beside this page tries it and must fail with the line in `probe_chunksize.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it. Today the way to work through a file piece by piece is the frame, or `to_reader()` on its answer.
- The example writes a 5000-row file so that it runs in the check; the same code is what you would write for a larger file.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11, works)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37, works)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99, works)
