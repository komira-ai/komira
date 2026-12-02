# How do I loop over the rows of a table?

Read the answer with `toArrow()` and loop over the `Table` with `for ... of`: each row reads a column by name. For a large answer, loop over its record batches with `for await`, and over each batch's rows.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,200\n");

const s = new Session();

// Read the rows into an apache-arrow Table, then loop over it: each row is an
// object keyed by column name. An integer column gives a bigint, which a
// template string writes without its n.
const table = await (await s.sql("SELECT * FROM read_csv('orders.csv') ORDER BY order_id")).toArrow();
for (const row of table) {
  console.log(`${row["order_id"]} ${row["customer"]} ${row["amount"]}`);
}

// for await hands over the answer's record batches one at a time, each as
// apache-arrow data, and each batch's rows are looped over the same way.
for await (const batch of await s.sql("SELECT customer, amount FROM read_csv('orders.csv') ORDER BY customer")) {
  for (const row of batch) {
    console.log(`${row["customer"]}: ${row["amount"]}`);
  }
}

// An answer with no row: the loop body never runs.
let seen = 0;
for await (const batch of await s.sql("SELECT * FROM read_csv('orders.csv') WHERE amount > 1000")) {
  for (const _row of batch) {
    seen += 1;
  }
}
console.log(`rows over 1000: ${seen}`);

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
1 Ana 120
2 Bo 80
3 Cy 200
Ana: 120
Bo: 80
Cy: 200
rows over 1000: 0
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also loops over the rows of a pandas-shaped frame after `materialize()`; the TypeScript package has no frame API, so the example loops over the answers of SQL.
- Looping row by row is slow in any engine: when the work is a calculation, write it in SQL (`SELECT amount * 2 ...`), and loop only to hand rows to other code.
- `for await` hands over a `Result`'s record batches in order, one at a time, without making one `Table` of them all. The answer is already computed, and held in native memory, when `sql` resolves: to keep a large answer small, filter or `LIMIT` it in the query. The batch sizes are the engine's: rely on the order of the rows, not on where a batch ends. Leaving the loop early with `break` releases the batches not read.
- A `Result` is read once: use `toArrow()` or `for await`, not both; a second read rejects with `KomiraError`.
- An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; a template string writes it without the `n`. An answer with no row loops zero times.
- Rows come back in no promised order unless the query sorts them, so every query that returns rows ends in `ORDER BY`.

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- [How do I turn a table into a list of dicts?](../67-turn-table-list-dicts/page.md) (rank 67)
