# How do I select columns and filter rows?

Name the columns in `SELECT` and the condition in `WHERE` of the SQL text you pass to `s.sql(...)`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n",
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

// The columns you want in SELECT, the condition in WHERE.
await print(await s.sql(
  "SELECT order_id, customer, amount FROM read_csv('orders.csv')" +
    " WHERE amount > 100 ORDER BY order_id",
));

// Several conditions, and a list of allowed values.
await print(await s.sql(
  "SELECT order_id, region FROM read_csv('orders.csv')" +
    " WHERE amount >= 45 AND region IN ('east', 'north') ORDER BY order_id",
));

// Conditions on two columns, one column selected.
await print(await s.sql(
  "SELECT order_id FROM read_csv('orders.csv')" +
    " WHERE region = 'west' AND amount > 100 ORDER BY order_id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
order_id	customer	amount
1	Ana	120
4	Cy	200
5	Bo	150
order_id	region
1	east
3	east
4	north
order_id
5
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Combine conditions with `AND` and `OR`; `IN (...)` keeps rows whose value is in a list. The pandas-shaped frame of the Python example has no counterpart in this package, so the example shows only the SQL.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. Python prints the same values with no difference here, since the selected columns are integers and strings.

## Related

- How do I filter rows where a value is in a list? (rank 29)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
