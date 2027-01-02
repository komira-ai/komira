# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `FROM read_parquet('./sales_*.parquet')` reads every file it matches as one table. For CSV, the example names each file in `read_csv('<file>')` and stacks them with `UNION ALL`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>' (FORMAT parquet)` or `(FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (2, 2, 2 and 1 for the Parquet files, then 2, 2 and 2 for the CSV files).
- `read_parquet('./sales_*.parquet')` reads every file the pattern matches as one table. `notes.parquet` sits beside them and is not read, because its name does not match. The files must have the same columns in the same types.
- The pattern names its folder, `./`, here the working folder: a pattern with no folder part, `sales_*.parquet`, matches no file today and fails with `PARQUET_GLOB_NO_MATCH`.
- This page shows one pattern in one folder. A pattern over folders, such as `ds/**/*.parquet`, and a `FROM 'sales/*.parquet'` with no `read_parquet`, are described on the Python page of this question.
- `UNION ALL` stacks the rows of the CSV files, one `read_csv` per file. Its rows have no promised order, so the query sorts them.
- `sum(amt)` of an integer column prints as its digits.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)
