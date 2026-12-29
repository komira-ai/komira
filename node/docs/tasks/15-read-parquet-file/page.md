# How do I read a Parquet file?

Name the file in the query with `read_parquet('file')`, or write its name in `FROM 'file.parquet'`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet file is made in the example itself: `COPY (<query of literal rows>) TO 'people.parquet' (FORMAT parquet)`, run through `s.sql`, writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- The file is read in the query, with `read_parquet('people.parquet')` or `FROM 'people.parquet'`, where the Python example binds it to the name `people` with `add_sql_binding`. The package's `registerParquet` registers a file as a table too, but this example does not use it.
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which Parquet stores as a null and `read_parquet` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. The example's scores are whole numbers, so they print the same bytes as in the Python example.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read a JSON file and write the records to a database? (rank 22)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
