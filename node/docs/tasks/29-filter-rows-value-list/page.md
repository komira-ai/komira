# How do I filter rows where a value is in a list?

Use `WHERE region IN ('east', 'north')` in the SQL text you pass to `s.sql(...)`; `NOT IN` keeps the other rows. A list in a variable is written into the text, each string quoted.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Cy,south,60\n",
);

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

// A list of strings written as a SQL list: each value quoted, a quote
// inside a value doubled.
function sqlList(values: readonly string[]): string {
  return values.map((v) => "'" + v.replace(/'/g, "''") + "'").join(", ");
}

const wanted = ["east", "north"];
const s = new Session();

// IN keeps the rows whose value is in the list.
await print(await s.sql(
  "SELECT order_id, region FROM read_csv('orders.csv')" +
    ` WHERE region IN (${sqlList(wanted)}) ORDER BY order_id`,
));

// NOT IN keeps the others.
await print(await s.sql(
  "SELECT order_id, region FROM read_csv('orders.csv')" +
    ` WHERE region NOT IN (${sqlList(wanted)}) ORDER BY order_id`,
));

// Numbers work the same way.
const ids = [2, 4, 6];
await print(await s.sql(
  "SELECT order_id, customer FROM read_csv('orders.csv')" +
    ` WHERE order_id IN (${ids.join(", ")}) ORDER BY order_id`,
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
order_id	region
1	east
3	east
4	north
order_id	region
2	west
5	west
6	south
order_id	customer
2	Bo
4	Cy
6	Cy
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `IN (...)` keeps the rows whose value equals one of the list; `NOT IN (...)` keeps the others.
- `sql()` takes the query as one string, with no parameters, so the list goes into the text. `sqlList` quotes each string and doubles a quote inside it, so a value such as `O'Brien` stays one string; numbers are joined as they are. The pandas-shaped `isin` of the Python example has no counterpart in this package.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
