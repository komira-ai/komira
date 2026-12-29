import { writeFileSync } from "node:fs";

import { Session, coalesce, col, concatString, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// Sales whose category is spelled several ways. The quotes keep the spaces
// at the ends of the values.
writeFileSync(
  "sales.csv",
  "id,category,amount\n" +
    "1,Books,10\n" +
    '2,"  books",20\n' +
    '3,"BOOKS ",5\n' +
    "4,Toys,7\n" +
    "5,toys,8\n" +
    "6,Tys,3\n" +
    "7,Games,4\n" +
    "8,games,6\n",
);
// A table of known misspellings and what each should become.
writeFileSync("fixes.csv", "raw,clean\ntys,toys\n");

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

const sales = scanCsv("sales.csv", { session: s });

// The spellings as they are, each between brackets to show its spaces:
// eight values for three categories.
await print(
  await sales
    .groupBy("category")
    .agg(col("id").count().alias("n"))
    .select(concatString([lit("["), col("category"), lit("]")], "").alias("category"), "n")
    .sort("category")
    .collect(),
);

// str.stripChars and str.toLowerCase, then map the known misspellings
// through the lookup table: a left join keeps every sale, and coalesce keeps
// the cleaned value where the table has no fix for it.
const cleaned = sales.select(col("category").str.stripChars().str.toLowerCase().alias("category"), "amount");
const fixes = scanCsv("fixes.csv", { session: s });
await print(
  await cleaned
    .join(fixes, { how: "left", leftOn: "category", rightOn: "raw" })
    .select(coalesce("clean", "category").alias("category"), "amount")
    .groupBy("category")
    .agg(col("amount").sum().alias("total"))
    .sort("category")
    .collect(),
);

// For a few fixes, when/then/otherwise does it without a table.
const lowered = col("category").str.stripChars().str.toLowerCase();
await print(
  await sales
    .select(when(lowered.eq(lit("tys"))).then(lit("toys")).otherwise(lowered).alias("category"))
    .groupBy("category")
    .agg(col("category").count().alias("n"))
    .sort("category")
    .collect(),
);

s.close();
