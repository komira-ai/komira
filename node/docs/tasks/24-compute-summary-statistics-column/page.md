# How do I compute summary statistics of a column?

Aggregate the column in one `select`: `len()`, `col("price").count()`, `nUnique()`, `min()`, `max()`, `sum()` and `mean()`. `median()`, `std()` and `var()` are there too.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- A missing value (an empty cell of the file) is skipped by every statistic but `len()`: it counts the 6 rows, `count()` the 5 values.
- `nUnique()` counts a missing value as a value of its own, as polars does, so the example takes one off with `when(len().gt(price.count())).then(1).otherwise(0)` when the column has a missing value, to get the 4 distinct prices.
- `median()`, `std()` and `var()` take the column the same way; the example prints only the statistics of its expected output.
- `len()`, `count()`, `min()`, `max()` and `sum()` of an integer column are 64-bit integers, which a row gives as a `bigint`; `String` writes it without the `n`. `mean()` is a double: `String` writes 26.2 as it is, and a whole mean without a trailing `.0`, where Python prints `26.0`.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
