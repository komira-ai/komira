# How do I join two tables on a key?

Write `JOIN ... ON` with the key in the condition: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id` pairs each order with its customer, and `LEFT JOIN` keeps the orders that have none.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `JOIN` is an inner join: order 13 has customer 4, who is not in `customers.csv`, so it is dropped. `LEFT JOIN` keeps it and gives NULL for the customer's columns, which `print` writes as `NULL`.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- A NULL key matches nothing in an `ON` equality.
- Both files have a `city` column. Name each as `o.city` and `c.city` and give each its own output name, as the last query does; the result of one query must not repeat a column name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. Python prints the same values as `10` and `120`, and a Python float `7.0` would print as `7.0` where `String(7.0)` gives `7`; this example has no float.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
