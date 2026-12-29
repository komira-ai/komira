import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

// ISO text (YYYY-MM-DD) is read as a date by read_csv itself.
writeFileSync("orders.csv", "id,shipped\n1,2026-09-15\n2,2026-10-01\n3,2026-12-31\n");
const types = await (await s.sql("SELECT shipped FROM read_csv('orders.csv')")).toArrow();
console.log(String(types.schema.fields[0]?.type));
await print(await s.sql(
  "SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day," +
    " date_diff('day', DATE '2026-09-01', shipped) AS days" +
    " FROM read_csv('orders.csv') WHERE shipped >= DATE '2026-10-01' ORDER BY id",
));

// Any other format: strptime(text, format) parses the text in the query,
// by a format of % directives, and gives a timestamp.
writeFileSync("us_orders.csv", "id,shipped\n1,09/15/2026\n2,10/20/2026\n3,12/31/2026\n");
await print(await s.sql(
  "SELECT id, year(strptime(shipped, '%m/%d/%Y')) AS year," +
    " month(strptime(shipped, '%m/%d/%Y')) AS month, day(strptime(shipped, '%m/%d/%Y')) AS day" +
    " FROM read_csv('us_orders.csv')" +
    " WHERE strptime(shipped, '%m/%d/%Y') < TIMESTAMP '2026-12-01 00:00:00' ORDER BY id",
));

// ISO text in a column of text: TRY_CAST gives the date, and NULL for text
// that is not one (CAST would fail the query on "unknown").
writeFileSync("mixed_orders.csv", "id,shipped\n1,2026-09-15\n2,unknown\n3,2026-12-31\n");
await print(await s.sql(
  "SELECT id, year(TRY_CAST(shipped AS DATE)) AS year, month(TRY_CAST(shipped AS DATE)) AS month" +
    " FROM read_csv('mixed_orders.csv') ORDER BY id",
));

s.close();
