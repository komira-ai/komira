# How do I bucket numeric values into bins?

Label each range with `when(...).then(...).otherwise(...)`, or subtract the remainder (`col("score").sub(col("score").rem(20))`) to get bins of equal width, and count the rows of each bin with `groupBy("lo").agg(len())`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("<file>")` reads a CSV file lazily, and nothing is read until `collect()`, where the Python example reads the files with `komira.read_csv` and `pl.scan_csv`.
- `when` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `otherwise` value, or NULL without one; a NULL score matches no `gtEq` test.
- `score - score % 20` keeps an integer an integer: 95 gives 80, and 100 gives 100, a bin of its own.
- A bin that no row falls in has no row in the `groupBy` result.
- Rows come back in no promised order unless the frame is sorted, so every query ends in `sort`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `len()` answers a 64-bit integer too.

## Related

- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
