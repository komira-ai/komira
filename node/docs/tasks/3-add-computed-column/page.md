# How do I add a new column computed from other columns?

Write the arithmetic as a `SELECT` expression with an alias: `SELECT item, qty + spare AS stock FROM read_csv('orders.csv')` returns the new column beside the others.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "item,qty,spare,price\npen,5,1,2.5\nink,3,0,7.25\npad,4,2,6.0\n");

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

// Each computed column is an expression with an alias in SELECT.
// int + int is an int, int * float is a float, and / gives a float.
await print(await s.sql(
  "SELECT item, qty + spare AS stock, price * qty AS total," +
    " (qty + spare) / 2 AS half FROM read_csv('orders.csv') ORDER BY item",
));

// A computed column can feed another one through a subquery in FROM.
await print(await s.sql(
  "SELECT item, stock, stock * 2 AS doubled" +
    " FROM (SELECT item, qty + spare AS stock FROM read_csv('orders.csv')) AS t" +
    " ORDER BY item",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
item	stock	total	half
ink	3	21.75	1.5
pad	6	24	3
pen	6	12.5	3
item	stock	doubled
ink	3	6
pad	6	12
pen	6	12
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A computed column is any expression in the `SELECT` list; `AS name` names it. A column of the same `SELECT` cannot be used by another expression there, so the second query selects `stock` in a subquery and uses it in the outer query.
- `String()` writes a value as JavaScript does, which differs from Python for a float: `24.0` prints as `24` and `3.0` as `3`, while `21.75` and `1.5` print as they are. The Python output shows `24.0` and `3.0`.
- An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- The pandas-shaped `assign` and the polars-shaped `with_columns` of the Python page have no TypeScript form; the `SELECT` expression is the form shown here.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- How do I add a column with if/else (case when) logic? (rank 30)
- How do I change a column's data type? (rank 12)
- How do I apply a function to every value in a column? (rank 17)
