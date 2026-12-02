# How do I reorder columns?

Name the columns in the `SELECT` list in the order you want them. For a `Table` already in hand, `select([...])` keeps the columns it names in the order it names them.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,200\n");

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

const s = new Session();

// LIMIT 0 answers no row: the file's column names, in the file's order.
await print(await s.sql("SELECT * FROM read_csv('orders.csv') LIMIT 0"));

// The columns come out in the order SELECT names them.
await print(await s.sql("SELECT amount, order_id, customer FROM read_csv('orders.csv') ORDER BY order_id"));

// To move one column to the front, name it first, then the others.
await print(await s.sql("SELECT customer, order_id, amount FROM read_csv('orders.csv') ORDER BY order_id"));

// A Table already in hand: select() keeps the columns it names, in the order
// it names them, and leaves out a name the Table does not have.
const table = await (await s.sql("SELECT * FROM read_csv('orders.csv') ORDER BY order_id")).toArrow();
const names = table.schema.fields.map((f) => f.name);
for (const order of [["customer", "amount", "order_id"], [...names].sort(), ["amount", "price"]]) {
  const reordered = table.select(order);
  console.log(`${order.join(",")} -> ${reordered.schema.fields.map((f) => f.name).join(",")}`);
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
order_id	customer	amount
amount	order_id	customer
120	1	Ana
80	2	Bo
200	3	Cy
customer	order_id	amount
Ana	1	120
Bo	2	80
Cy	3	200
customer,amount,order_id -> customer,amount,order_id
amount,customer,order_id -> amount,customer,order_id
amount,price -> amount
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also reorders with the pandas-shaped `df[[...]]` and the polars-shaped `select`; the TypeScript package has no frame API, so the example reorders in SQL, and with `select` on the `Table` it read.
- `LIMIT 0` answers the columns of a query and no row, so `print` writes the file's column names alone, in the file's order.
- To move one column, name it where it goes and the others in their order. A star beside other items, as in DuckDB's `SELECT customer, * EXCLUDE (customer)`, is refused today: `sql` rejects with `UnsupportedOperation` (komira-ai/komira#2622).
- `Table.select` gives a new `Table` and leaves the first as it was; it leaves out a name the `Table` does not have, with no error, as `price` is left out above. Pass every name to keep every column: `[...names].sort()` puts them in alphabetical order.
- Rows come back in no promised order unless the query sorts them, so every query that returns rows ends in `ORDER BY order_id`.

## Related

- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I turn a table into a list of dicts?](../67-turn-table-list-dicts/page.md) (rank 67)
