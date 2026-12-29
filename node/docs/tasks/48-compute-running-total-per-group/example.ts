import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Sales per store and day, not in order. South sells twice on day 2, and
// north's day 4 has no amount: its field is empty, which reads as NULL.
writeFileSync(
  "sales.csv",
  "store,day,amount\nnorth,2,30\nsouth,1,5\nnorth,1,10\nsouth,2,15\nnorth,3,20\nsouth,2,25\nnorth,4,\n",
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

// One running total per store: the window adds each row to the rows before
// it in its partition. amount breaks the tie between south's two day-2 rows,
// so the order, and each running total, is fixed.
await print(await s.sql(
  "SELECT store, day, amount, SUM(amount) OVER (PARTITION BY store ORDER BY day, amount" +
    " ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running" +
    " FROM read_csv('sales.csv') ORDER BY store, day, amount",
));

// Without ROWS, the default frame takes rows with equal ORDER BY values as
// one step: both of south's day-2 rows get the total through day 2.
await print(await s.sql(
  "SELECT store, day, amount, SUM(amount) OVER (PARTITION BY store ORDER BY day) AS through_day" +
    " FROM read_csv('sales.csv') ORDER BY store, day, amount",
));

s.close();
