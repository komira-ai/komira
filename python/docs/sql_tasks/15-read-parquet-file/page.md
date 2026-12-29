# How do I read a Parquet file?

Name the file in the query with `read_parquet('file')`, or write its name in `FROM 'file.parquet'`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.parquet' (FORMAT parquet)` writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which Parquet stores as a null and `read_parquet` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- `read_parquet('people.parquet')` and `FROM 'people.parquet'` read the file in the query, with no step to register it first. The file's footer gives the column names and types.
- `read_parquet` also takes a pattern such as `'data/*.parquet'` for many files (rank 19).
- Every value the example prints is an integer or a string. The example's scores are whole numbers because a float would print as `9.0`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read a JSON file and write the records to a database? (rank 22)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
