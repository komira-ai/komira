import { writeFileSync } from "node:fs";

import { Session, col, scanCsv, type Result } from "@komira-ai/komira";

// ana and bo tie in north.
writeFileSync(
  "sales.csv",
  "rep,region,amount\nana,north,100\nbo,north,100\ncy,north,70\ndi,south,90\ned,south,40\n",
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

// rank over a partition. Method "min" leaves a gap after a tie, "dense" does
// not, and cumCount of the rows sorted by amount and then rep numbers them
// without ties, so rep breaks the tie to make its numbers fixed.
const sales = scanCsv("sales.csv", { session: s });
const rank = { method: "min", descending: true } as const;
await print(
  await sales
    .sort(["amount", "rep"], [true, false])
    .select(
      "region",
      "rep",
      "amount",
      col("amount").rank(rank).over("region").alias("rnk"),
      col("amount").rank({ method: "dense", descending: true }).over("region").alias("dense"),
      col("rep").cumCount().over("region").alias("rn"),
    )
    .sort(["region", "rn"])
    .collect(),
);

// Without a partition, one ranking over every row.
await print(
  await sales
    .select("rep", "region", "amount", col("amount").rank(rank).alias("overall"))
    .sort(["overall", "rep"])
    .collect(),
);

// Keep the best rank of each region: the rank is computed in a column and
// filtered. Both north reps tie at rank 1.
await print(
  await sales
    .withColumns(col("amount").rank(rank).over("region").alias("rnk"))
    .filter(col("rnk").eq(1))
    .select("region", "rep", "amount")
    .sort(["region", "rep"])
    .collect(),
);

s.close();
