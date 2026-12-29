# How do I read a CSV file?

Name the file in `scanCsv('people.csv')`, which gives a lazy frame, and read it with `collect()`: the column names come from the header line and the types from the rows.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- Nothing is read until `collect()` runs the frame; each `collect()` reads the file again.
- An empty field reads as null: `apache-arrow` gives it as `null`, printed `NULL`.
- `toArrow()` gives an `apache-arrow` `Table`, whose `schema` names each column's Arrow type. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`. A float column is a `number`, and `String` writes `7.0` as `7`, where Python writes `7.0`.
- `scanCsv` takes options after the path: `sep` is one character (`sep: "\t"` reads a tab-separated file), and `hasHeader: false` reads a file with no header line.
- Rows come back in no promised order unless the frame sorts them, so each frame that prints rows ends in `sort("id")`.

## Related

- How do I read a Parquet file? (rank 15)
- How do I read many files matching a pattern into one table? (rank 19)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
