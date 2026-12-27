# How do I remove duplicate rows?

Use `scanCsv(path).unique()` to drop the rows that are equal on every column. To keep one whole row per value of some columns, rank the rows with `col("id").rank("min").over("name")` and keep rank 1 with `filter(...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('people.csv')`, which reads it when `collect()` runs. Rows 1 and 2 are written twice in the file.
- `unique()` compares every column, so the two copies of row 1 and of row 2 become one each and four rows are left. Rows 1 and 4 share a name but differ in city, so both stay. `unique({ subset: "name" })` compares the name alone and keeps any one row of each name.
- `col("id").rank("min", true).over("name").eq(1)` numbers the rows of each name by id from the highest and keeps number 1: Ana keeps row 4. With `rank("min")` the numbering starts at the lowest id, so Ana keeps row 1. The example drops the copies with `unique()` first, so the ids of a name are distinct and each row has its own rank; rows tied on the ranked column would share rank 1 and all be kept, so rank a column that tells the rows apart. `rank("ordinal")`, which numbers ties by row order, is refused: a plan has no row order.
- `unique({ keep: "none" })` keeps only the rows that no other row equals: rows 3 and 4, since rows 1 and 2 each have a copy. `keep: "first"` and `"last"` are refused, as a plan has no row order.
- `len()` counts rows; `select(len().alias("rows_kept"))` answers one row with the number left.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `unique()` gives rows in no promised order, so every query that returns more than one row ends in `sort(...)`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
