# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate, count each group with `len()` and keep the groups with `col("n").gt(1)`, or put a window count on every row with `len().over(...)` and filter on it; `col("id").cumCount().over(...)` keeps only the extra copies.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("people.csv")`, where the Python example reads it with `read_csv`. The Python example also uses the pandas-shaped `groupby(...).transform("count")` and the polars-shaped `pl.len().over(...)`.
- The first frame lists each duplicated key with how many rows share it. The third keeps every row of a duplicated group; the fourth numbers the rows of a group with `cumCount` over `orderBy: "id"` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `groupBy` and `partitionBy`: `email` alone finds rows 1 and 3 as duplicates, while `name` and `email` together do not, as the second frame shows.
- Rows 7 and 8 have no email: an empty cell of the file reads as NULL. `groupBy` puts every row whose key is NULL in one group, so the first frame reports them as duplicates of each other (`NULL 2`, last, because `sort("email", false, true)` puts NULL after the values). The third frame leaves them out with `filter(col("email").isNotNull())`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `len()` is a 64-bit integer too.
- Rows come back in no promised order unless the frame sorts them, so every frame ends in `sort`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
