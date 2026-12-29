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
