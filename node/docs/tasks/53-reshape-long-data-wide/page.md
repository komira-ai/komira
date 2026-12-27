# How do I reshape long data to wide?

Group by the row key and aggregate one `when(...).then(...).otherwise(null)` per new column: `groupBy("name").agg(when(col("quarter").eq(lit("q1"))).then(col("score")).otherwise(null).max().alias("q1"))`. A left `join` of one frame per value does the same. There is no `pivot` verb yet, and the reshape that finds the columns in the data is not served.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv` reads the file when the frame is collected, with `collect()`, on the default session.
- A group is every row of one `name`: a name with no row for a quarter gets NULL (Bo has no `q2`, Cy has no `q3`), because `otherwise(null)` leaves the other quarters' rows out of the aggregate.
- With more than one row per name and quarter, the aggregate decides what the cell holds: Cy's two `q2` scores give 4 with `max` and 6 with `sum`.
- The new columns are the values you write, named by `alias`. A value written that is in no row still makes a column, of NULLs (`q4`). A sum over no value is 0 in the frame, where SQL's is NULL, so the `sum` table takes the sum only where the quarter's count is above 0.
- The join form starts from the distinct names, `select("name").unique()`, and left joins one grouped frame per quarter on `name`, so a missing quarter is NULL there too.
- The new columns have to be named in the program; making them from the values found in the data is not served yet (komira-ai/komira#2606).
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `max()` and `sum()` of an integer column are integers, which a row gives as a `bigint`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
