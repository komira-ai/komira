import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

// Window functions over a partition. RANK leaves a gap after a tie,
// DENSE_RANK does not, ROW_NUMBER numbers the rows without ties, so rep
// breaks the tie to make its numbers fixed.
await print(await s.sql(
  "SELECT region, rep, amount," +
    " RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk," +
    " DENSE_RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS dense," +
    " ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC, rep) AS rn" +
    " FROM read_csv('sales.csv') ORDER BY region, rn",
));

// Without PARTITION BY, one ranking over every row.
await print(await s.sql(
  "SELECT rep, region, amount, RANK() OVER (ORDER BY amount DESC) AS overall" +
    " FROM read_csv('sales.csv') ORDER BY overall, rep",
));

// Keep the best rank of each region: the rank is computed in a subquery and
// filtered in the outer WHERE. Both north reps tie at rank 1.
await print(await s.sql(
  "SELECT region, rep, amount FROM (SELECT region, rep, amount," +
    " RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk" +
    " FROM read_csv('sales.csv')) AS ranked WHERE rnk = 1 ORDER BY region, rep",
));

s.close();
