# How do I cross-tabulate two columns?

Group by the first column and sum one `when(col("priority").eq(lit("high"))).then(1).otherwise(0)` per listed value of the second: each sum counts the rows of a pair. Grouping by both columns and counting with `len()` gives the long form.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('tickets.csv')`. A string operand of `eq` is a column name, so the text is written `lit("high")`.
- `groupBy("team").agg(...)` has one row per team. Each `when(...).then(1).otherwise(0).sum()` adds 1 for each row of that priority and 0 for the others, so a pair that never occurs counts 0 (api has no `high`, data no `low`). `len()` beside them is each team's total.
- The values of the second column are written out in the program, one `when` for each; a value not written adds no column. The long form lists only the pairs that occur, and needs no list.
- The frame has no pivot verb, so the wide table is built with these conditional sums. The same sums give the table of any other aggregate: sum a value column in place of the 1.
- `toArrow()` gives an `apache-arrow` `Table`. The sums and `len()` are 64-bit integers, which a row gives as a `bigint`, and `String` writes them without the `n`.
- Groups come back in no promised order, so each frame ends in `sort`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
