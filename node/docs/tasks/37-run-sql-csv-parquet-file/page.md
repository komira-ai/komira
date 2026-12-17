# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Name the file in the query, `FROM 'sales.csv'`, `read_csv('<file>')` or `read_parquet('<file>')`, or register a Parquet file as a table with `Session.registerParquet`, and run the SQL with `Session.sql`. An in-memory table cannot be registered yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet file is made in the example itself: `COPY (<query of literal rows>) TO 'targets.parquet' (FORMAT parquet)`, run through `s.sql`, writes one file and answers one column, `Count`, with the number of rows it wrote (3). The CSV file is written with `writeFileSync`.
- `FROM '<path>'` picks the reader from the extension (`.csv`, `.parquet`, `.json`, `.jsonl` or `.ndjson`; any other extension, such as `.tsv` or `.csv.gz`, is refused by name, so spell the reader out). `read_csv('<path>')`, `read_parquet('<path>')` and `read_json('<path>')` say the same by name; `read_parquet` also takes a pattern of many files (rank 19).
- `registerParquet(name, path)` registers a Parquet file as the table `name`, for a query that reads it more than once or joins it with another. Registering a name again replaces it.
- This form does part of the task: it cannot register a CSV file, nor a table held in memory. The package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation`, so the CSV file is read in the query with `read_csv`; and it has no call that registers an `apache-arrow` `Table` under a name, which is the TypeScript counterpart of the DataFrame the Python example registers with `Session.register`. In the SQL text, a table that is no file is a query of its own, which `WITH` names, as the last query does; a table your program holds can be written to a CSV file and read with `read_csv`. komira-ai/komira#2591 tracks both.
- The Python example also prints the average amount of each region. `avg` answers a float, which `String` writes as `200` where Python writes `200.0`; this example prints `min` and `max`, which answer an integer.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I write a table to Parquet? (rank 27)
