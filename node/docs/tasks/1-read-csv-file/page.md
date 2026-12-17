# How do I read a CSV file?

Read it in the query with `read_csv('<file>')`: `await s.sql("SELECT * FROM read_csv('people.csv')")` takes the column names from the header line and the types from the rows.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('<file>')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- An empty field reads as NULL: `apache-arrow` gives it as `null`, printed `NULL`.
- `toArrow()` gives an `apache-arrow` `Table`, whose `schema` names each column's Arrow type. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`. A float column is a `number`, and `String` writes `7.0` as `7`, where Python writes `7.0`.
- `read_csv` takes options after the file name, each written `name = value`: `delim` is one character (`sep` and `delimiter` are the same option), and `header = false` reads a file with no header line, its columns named `column0`, `column1`, ... as DuckDB names them. In the TypeScript string, `'\t'` is a tab, so the SQL text holds the tab itself.
- Rows come back in no promised order unless the query sorts them, so each query that prints rows ends in `ORDER BY`.

## Related

- How do I read a Parquet file? (rank 15)
- How do I read many files matching a pattern into one table? (rank 19)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
