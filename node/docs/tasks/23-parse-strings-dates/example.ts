import { writeFileSync } from "node:fs";

import { col, date, scanCsv, type Result } from "@komira-ai/komira";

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

// ISO text (YYYY-MM-DD) is read as a date by scanCsv itself.
writeFileSync("orders.csv", "id,shipped\n1,2026-09-15\n2,2026-10-01\n3,2026-12-31\n");
const orders = scanCsv("orders.csv");
const types = await (await orders.select("shipped").collect()).toArrow();
console.log(String(types.schema.fields[0]?.type));
const shipped = col("shipped");
await print(
  await orders
    .filter(shipped.gtEq(date(2026, 10, 1)))
    .select(
      "id",
      shipped.dt.year().alias("year"),
      shipped.dt.month().alias("month"),
      shipped.dt.day().alias("day"),
      shipped.minus(date(2026, 9, 1)).dt.totalDays().alias("days"),
    )
    .sort("id")
    .collect(),
);

// Any other format: str.toDate reads the text by the format. A value that does
// not match makes collect() reject.
writeFileSync("us_orders.csv", "id,shipped\n1,09/15/2026\n2,10/20/2026\n3,12/31/2026\n");
const parsed = scanCsv("us_orders.csv").withColumns(col("shipped").str.toDate("%m/%d/%Y"));
await print(
  await parsed
    .filter(shipped.lt(date(2026, 12, 1)))
    .select("id", shipped.dt.year().alias("year"), shipped.dt.month().alias("month"), shipped.dt.day().alias("day"))
    .sort("id")
    .collect(),
);
