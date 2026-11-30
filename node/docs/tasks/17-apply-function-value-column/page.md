# How do I apply a function to every value in a column?

Write the function as a built-in SQL function in `SELECT`, `WHERE` or an aggregate, and the engine runs it over every value of the column. A function of your own is not available yet, so this form is partial.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file. Prices are whole numbers of cents.
writeFileSync("items.csv", "name,price,qty\nana,1050,4\nbo,325,9\ncy,800,16\n");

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

// A function of a column is an expression in SELECT, and the engine runs it
// over every value of the column.
await print(await s.sql(
  "SELECT name, upper(name) AS shout, length(name) AS letters," +
    " replace(name, 'a', '4') AS swapped, price * 2 AS double_price," +
    " abs(qty - 10) AS gap," +
    " CASE WHEN price > 500 THEN 'high' ELSE 'low' END AS band" +
    " FROM read_csv('items.csv') ORDER BY name",
));

// A function of a column can also filter rows, or feed an aggregate.
await print(await s.sql(
  "SELECT name FROM read_csv('items.csv') WHERE length(name) > 2 ORDER BY name",
));
await print(await s.sql(
  "SELECT sum(abs(qty - 10)) AS total_gap, max(length(name)) AS longest" +
    " FROM read_csv('items.csv')",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
name	shout	letters	swapped	double_price	gap	band
ana	ANA	3	4n4	2100	6	high
bo	BO	2	bo	650	1	low
cy	CY	2	cy	1600	6	high
name
ana
total_gap	longest
13	3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('items.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A function of a column is an expression: `upper(name)`, `length(name)`, `replace(name, 'a', '4')`, `abs(qty - 10)`, `price * 2` and `CASE WHEN ... END` each give one value per row. The same expression can sit in `WHERE`, as in `WHERE length(name) > 2`, or inside an aggregate, as in `sum(abs(qty - 10))`.
- What is missing is a function of your own run by the engine. A name that is not a built-in is refused by name, and `probe_user_function.ts` beside this page calls `shout(name)` and must fail with the line in `probe_user_function.error.txt`. A JavaScript function applied to the rows after `toArrow()` is possible, but it runs in Node and not in komira, so it does not count as this form. A Python function called from SQL is komira-ai/komira#2330.
- `round(x, digits)` is refused by name: only `round(x)` runs.
- The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`, and so does `sum`, whose decimal result `String` writes as its digits; `String` writes a bigint without the `n`. Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
