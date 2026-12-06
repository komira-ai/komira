# How do I rename columns?

Give a column a new name with `AS` in `SELECT`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n");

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

// AS gives a column a new name in the result.
await print(await s.sql(
  "SELECT order_id AS id, customer AS name, amount AS total" +
    " FROM read_csv('orders.csv') ORDER BY id",
));

// An alias also names a computed column, and the other columns keep their names.
await print(await s.sql(
  "SELECT order_id, customer, amount * 2 AS double_amount" +
    " FROM read_csv('orders.csv') ORDER BY order_id",
));

// A column list after a subquery's alias renames its columns by position.
await print(await s.sql(
  "SELECT x, y FROM (SELECT order_id, amount FROM read_csv('orders.csv')) d (x, y)" +
    " ORDER BY x",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	total
1	Ana	120
2	Bo	80
3	Cy	45
order_id	customer	double_amount
1	Ana	240
2	Bo	160
3	Cy	90
x	y
1	120
2	80
3	45
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `expr AS name` names a column of the result, whether it is a column of the file or a computed value, and `ORDER BY` can use the new name.
- `(SELECT ...) d (x, y)` gives the columns of a subquery new names by position.
- `SELECT * RENAME (...)` is refused by name, with the advice to select the columns and rename with `AS`; the column list of a table alias (`FROM t AS x(a, b)`) and `ALTER TABLE ... RENAME COLUMN` are not supported today.
- An alias is a plain name: a double-quoted identifier such as `AS "Total Amount"` is refused (komira-ai/komira#2382).
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- How do I lowercase, trim and replace text in a column? (rank 42)
