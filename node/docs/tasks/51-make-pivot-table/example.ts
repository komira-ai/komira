import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// south sells only caps, a product the pivots below do not list.
writeFileSync(
  "sales.csv",
  "region,product,amount\neast,pen,10\neast,ink,5\nwest,pen,7\nwest,pen,3\nnorth,ink,9\nsouth,cap,4\n",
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

// PIVOT: one column per listed product, one output row per region. A pair
// that never occurs is NULL.
await print(await s.sql(
  "SELECT * FROM read_csv('sales.csv') PIVOT (sum(amount) FOR product IN ('pen', 'ink'))" +
    " ORDER BY region",
));

// count instead of sum: a pair that never occurs counts 0.
await print(await s.sql(
  "SELECT * FROM read_csv('sales.csv') PIVOT (count(amount) FOR product IN ('pen', 'ink'))" +
    " ORDER BY region",
));

// The same table with one conditional sum per new column; ELSE 0 turns a
// missing pair into 0.
await print(await s.sql(
  "SELECT region," +
    " sum(CASE WHEN product = 'pen' THEN amount ELSE 0 END) AS pen," +
    " sum(CASE WHEN product = 'ink' THEN amount ELSE 0 END) AS ink" +
    " FROM read_csv('sales.csv') GROUP BY region ORDER BY region",
));

s.close();
