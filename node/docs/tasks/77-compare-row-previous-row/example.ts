import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Daily sales, one row per step t.
writeFileSync("sales.csv", "t,sales\n1,10\n2,13\n3,13\n4,9\n");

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

// lag looks at the previous row in the window's order, lead at the next
// one; both read NULL where there is no such row. The change from the
// previous row is the value minus its lag.
await print(await s.sql(
  "SELECT t, sales, lag(sales) OVER (ORDER BY t) AS prev, lead(sales) OVER (ORDER BY t) AS nxt," +
    " sales - lag(sales) OVER (ORDER BY t) AS change FROM read_csv('sales.csv') ORDER BY t",
));

// The change as a whole percent of the previous value (round() gives a
// DOUBLE, which the cast makes an integer), and the direction as a word.
await print(await s.sql(
  "SELECT t, sales, CAST(round((sales - prev) * 100.0 / prev) AS BIGINT) AS pct," +
    " CASE WHEN prev IS NULL THEN 'first' WHEN sales > prev THEN 'up'" +
    " WHEN sales < prev THEN 'down' ELSE 'same' END AS direction" +
    " FROM (SELECT t, sales, lag(sales) OVER (ORDER BY t) AS prev FROM read_csv('sales.csv')) AS steps" +
    " ORDER BY t",
));

s.close();
