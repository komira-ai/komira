# How do I convert a column to numbers, turning bad values into null?

In the SQL text, keep each value that matches a number's pattern (`regexp_full_match`) and an empty string for the rest, write the result to a file with `COPY`, and read that file back: `read_csv` reads the column as numbers, with NULL in the empty fields. SQL's `TRY_CAST`, which would do it in one query, is not served yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: it converts plain integer and decimal spellings, through a file, and leaves the one-query conversion and DuckDB's other number spellings (such as `1e3`) undone. SQL `TRY_CAST`, which turns text that is not a number into NULL, is refused by name today, and so is `CAST` from text to a number (komira-ai/komira#2402). `probe_try_cast.ts` beside this page tries `TRY_CAST` and must fail with the line in `probe_try_cast.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The Python example converts with the polars-shaped `cast("int64", strict=False)`; the TypeScript package has no frame API, so the example converts in SQL. The CSV file is read in the query, with `read_csv('readings.csv')`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The example converts through a file: the `CASE` keeps the text of a value that matches the pattern and writes an empty string for the rest, and `read_csv` infers the new file's `count` as a 64-bit integer and its `level` as a `DOUBLE`, an empty field as NULL. The `CASE` needs its `ELSE ''`: a `CASE` over text with no `ELSE` is refused by name today. In the TypeScript string the pattern's `\.` is written `\\.`.
- The patterns take an optional sign, digits and, for `level`, an optional point with digits. Widen them if your data spells numbers another way, such as `1e3` or ` 7` with a space.
- `sql()` runs the statement when it is called, so the `COPY` has written `numbers.csv` once its promise settles, and its result need not be read.
- `sum` and `avg` skip the NULLs. A `DOUBLE` value is a `number`, which `String` writes as `7` for `7.0`; the mean is written with `toFixed(2)`. A 64-bit integer is a `bigint`, which `String` writes without the `n`.
- Rows come back in no promised order unless the query sorts them, so the queries that return several rows end in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
