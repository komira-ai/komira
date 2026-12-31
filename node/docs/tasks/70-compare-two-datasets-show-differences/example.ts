import { writeFileSync } from "node:fs";

import { coalesce, col, concat, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// Two versions of a small stock table, keyed by id. Row 5's old qty is
// missing: an empty field reads as NULL.
writeFileSync("stock_old.csv", "id,qty\n1,10\n2,5\n3,7\n5,\n");
writeFileSync("stock_new.csv", "id,qty\n2,5\n3,9\n4,3\n5,4\n");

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

// The key and the quantity of each version, named by the version, so the
// joined frame says which side a row came from.
const old = scanCsv("stock_old.csv").select(col("id").alias("old_id"), col("qty").alias("old_qty"));
const next = scanCsv("stock_new.csv").select(col("id").alias("new_id"), col("qty").alias("new_qty"));

// A full join on the key lines the versions up. A row with no partner was
// removed or added; a row whose two values differ changed. The last two
// tests catch a null against a number, which neq does not.
const both = old.join(next, { leftOn: "old_id", rightOn: "new_id", how: "full" });
await print(await both
  .filter(
    col("old_id").isNull()
      .or(col("new_id").isNull())
      .or(col("old_qty").neq(col("new_qty")))
      .or(col("old_qty").isNull().and(col("new_qty").isNotNull()))
      .or(col("old_qty").isNotNull().and(col("new_qty").isNull())),
  )
  .select(
    coalesce("old_id", "new_id").alias("key_id"),
    when(col("new_id").isNull()).then(lit("removed"))
      .when(col("old_id").isNull()).then(lit("added"))
      .otherwise(lit("changed"))
      .alias("kind"),
    "old_qty",
    "new_qty",
  )
  .sort("key_id")
  .collect());

// old_qty.neq(new_qty) alone is null, not true, when one side is null: it
// finds row 3 and misses row 5.
await print(await old
  .join(next, { leftOn: "old_id", rightOn: "new_id" })
  .filter(col("old_qty").neq(col("new_qty")))
  .select(col("old_id").alias("id"))
  .sort("id")
  .collect());

// The rows of one version that the other does not hold, whole rows compared:
// stack the two versions with a flag of the side each row came from, group by
// the row, and keep the groups whose smallest flag is that of the first. A
// null counts as equal to a null here.
async function except(a: string, b: string): Promise<void> {
  const side = (path: string, flag: number) => scanCsv(path).select("id", "qty", lit(flag).alias("side"));
  await print(await concat([side(a, 1), side(b, 0)])
    .groupBy(["id", "qty"])
    .agg(col("side").min())
    .filter(col("side").eq(1))
    .select("id", "qty")
    .sort("id")
    .collect());
}
await except("stock_old.csv", "stock_new.csv");
await except("stock_new.csv", "stock_old.csv");
