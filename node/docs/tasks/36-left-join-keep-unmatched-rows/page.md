# How do I left join and keep unmatched rows?

Call `customers.join(orders, { on: "customer_id", how: "left" })`: every row of the left frame stays, and the right frame's columns are null where nothing matched.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read with `scanCsv('<file>')`, which reads each when `collect()` runs.
- Order 13 belongs to customer 9, who is not in `customers.csv`: a left join drops right rows with no left match. `how: "full"` keeps the unmatched rows of both sides; `how: "right"` keeps every order but drops Bo.
- A left join writes the key once: both files have a `customer_id` column and the result has one. A right column whose name the result already has takes the suffix `_right` (`suffix` changes it).
- To find the unmatched rows, filter on `col("order_id").isNull()`, a column of the right frame that is never null where a row matched. `how: "anti"` gives the same customers with only the left frame's columns.
- `col("order_id").count()` counts the values that are not null, so a customer with no order counts 0; `len()` counts the one row the left join gives Bo, so it answers 1.
- A null key matches nothing in the join.
- A join gives rows in no promised order. Sort them with `sort([...])`, using keys that leave no ties among the rows you print.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A null comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
