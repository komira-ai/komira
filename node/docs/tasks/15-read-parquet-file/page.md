# How do I read a Parquet file?

Name the file in `scanParquet('file.parquet')`, which gives a lazy frame, and read it with `collect()`; `select` chooses the columns.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet file is made in the example itself: `scanCsv('people.csv').sinkParquet('people.parquet')` reads a small CSV and writes one Parquet file, and resolves with the number of rows it wrote (3), which the example prints under `Count`.
- The file is read with `scanParquet('people.parquet')`. Nothing is read until `collect()` runs the frame; each `collect()` reads the file again.
- A missing value is an empty field of the CSV. It is a null in the Parquet file, and `scanParquet` reads it back as a null, which the example's `print` writes as `NULL`. The file's `score` column is an integer column, so Cy's missing score does not turn the other scores into text.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. The example's scores are whole numbers, so they print the same bytes as in the Python example.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read a JSON file and write the records to a database? (rank 22)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
