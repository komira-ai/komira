import { writeFileSync } from "node:fs";

import { Session, col, scanCsv, type Result } from "@komira-ai/komira";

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

writeFileSync(
  "sales.csv",
  "sold_on,amount\n" +
    "2026-10-01,10.5\n" +
    "2026-10-01,4.5\n" +
    "2026-10-02,20.0\n" +
    "2026-10-05,7.5\n" +
    "2026-10-07,8.5\n" +
    "2026-10-31,4.0\n" +
    "2026-11-02,6.5\n" +
    "2026-11-03,9.5\n",
);

// dt.truncate cuts each date down to the start of its day, week (Monday) or
// month; groupBy the bucket sums each one. The select gives the bucket's
// parts, and sort puts the buckets in date order.
const sales = scanCsv("sales.csv", { session: s });
for (const [unit, every] of [["day", "1d"], ["week", "1w"], ["month", "1mo"]] as const) {
  console.log(unit);
  await print(
    await sales
      .select(col("sold_on").dt.truncate(every).alias("bucket"), col("amount"))
      .groupBy("bucket")
      .agg(col("amount").sum().alias("total"), col("amount").count().alias("n"))
      .select(
        col("bucket").dt.year().alias("year"),
        col("bucket").dt.month().alias("month"),
        col("bucket").dt.day().alias("day"),
        col("total"),
        col("n"),
      )
      .sort(["year", "month", "day"])
      .collect(),
  );
}

s.close();
