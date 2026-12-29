# How do I replace specific values such as 'N/A' with null?

Say `when(col("score").eq(-1)).then(null).otherwise(col("score"))` to turn one placeholder into NULL, and `col("score").isIn([-1, -99])` as the condition to turn several.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `when(cond).then(null).otherwise(value)` is NULL where the condition holds and the value elsewhere. Matching is exact.
- The text placeholders (`N/A`, `n/a`, `-`) stay in the file's text columns here: the example cleans the numeric column, and `col("city").isIn([...])` as the condition does the same for a text column.
- After the replacement the values are real NULLs: `count()`, `min()` and `sum()` skip them. Over the raw column, `min()` finds the placeholder -99.
- `toArrow()` gives an `apache-arrow` `Table`. `len()`, `count()`, `min()` and `sum()` of an integer column are 64-bit integers, which a row gives as a `bigint`, and `String` writes them without the `n`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
