# How do I join two tables on a key?

Call `orders.join(customers, { on: "customer_id" })` on two lazy frames: it pairs each order with its customer, and `{ on: "customer_id", how: "left" }` keeps the orders that have none.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("<file>")` reads a CSV file lazily, and nothing is read until `collect()`, where the Python example reads the files with `komira.read_csv` and `pl.scan_csv`.
- `join` is an inner join by default: order 13 has customer 4, who is not in `customers.csv`, so it is dropped. `how: "left"` keeps it and gives NULL for the customer's columns, which `print` writes as `NULL`.
- The key `customer_id` is one column of the result, the left frame's.
- A join gives rows in no promised order. Sort them with `sort("order_id")`, using keys that leave no ties among the rows you print.
- A NULL key matches nothing.
- Both files have a `city` column. The left frame's keeps its name, and the right frame's takes the `suffix` (`_right` unless you give one; the example gives `_customer`). Rename each with `alias` so that the result does not repeat a column name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. Python prints the same values as `10` and `120`, and a Python float `7.0` would print as `7.0` where `String(7.0)` gives `7`; this example has no float.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
