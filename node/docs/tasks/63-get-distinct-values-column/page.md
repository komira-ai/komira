# How do I get the distinct values of a column?

Use `SELECT DISTINCT column` in the SQL text, and `count(DISTINCT column)` for how many there are; read the values into a TypeScript array from the result's `Table`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Order 6 has no region: its field is empty, which reads as NULL.
writeFileSync(
  "orders.csv",
  "order_id,customer,region\n1,Ana,east\n2,Bo,west\n3,Ana,east\n4,Cy,north\n5,Bo,west\n6,Di,\n",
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

const s = new Session();

// DISTINCT keeps one row per value, NULL among them, sorted for a stable
// order.
await print(await s.sql("SELECT DISTINCT region FROM read_csv('orders.csv') ORDER BY region"));

// count(DISTINCT ...) is how many values there are, NULL not counted.
await print(await s.sql("SELECT count(DISTINCT region) AS regions FROM read_csv('orders.csv')"));

// Over two columns, DISTINCT keeps one row per pair that occurs.
await print(await s.sql(
  "SELECT DISTINCT customer, region FROM read_csv('orders.csv') ORDER BY customer",
));

// The values as a TypeScript array: a string per value, null for NULL.
const table = await (await s.sql("SELECT DISTINCT region FROM read_csv('orders.csv') ORDER BY region")).toArrow();
const regions: unknown[] = table.toArray().map((row) => row["region"]);
console.log(JSON.stringify(regions));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region
east
north
west
NULL
regions
3
customer	region
Ana	east
Bo	west
Cy	north
Di	NULL
["east","north","west",null]
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also uses the pandas-shaped `drop_duplicates()` and `nunique`, and the polars-shaped `unique()` and `n_unique()`; the TypeScript package has no frame API, so the example does it in SQL.
- `DISTINCT` gives the values in no promised order: add `ORDER BY` before you rely on the order, as the example does.
- Over several columns, `SELECT DISTINCT customer, region` keeps one row per combination that occurs, not the distinct values of each column on its own.
- `SELECT DISTINCT region` gives NULL as one of the values, and `ORDER BY` puts it last; `count(DISTINCT region)` does not count it, so the count is 3 where the list has 4 rows.
- `table.toArray()` gives the rows; `row["region"]` is a string, or `null` for a NULL, which `JSON.stringify` writes as `null`. Order 6's empty `region` field reads as NULL. `count` answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I find (not drop) duplicate rows? (rank 57)
