import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Sales per rep, in three regions.
writeFileSync(
  "sales.csv",
  "region,rep,amount\neast,Ana,120\neast,Bo,80\neast,Cy,200\neast,Di,150\n" +
    "west,Ed,90\nwest,Flo,60\nwest,Gus,300\nnorth,Hal,50\n",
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

// Number the rows in each group with ROW_NUMBER, then keep numbers up to 2.
await print(await s.sql(
  "SELECT region, rep, amount FROM (" +
    " SELECT region, rep, amount," +
    " ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) AS rn" +
    " FROM read_csv('sales.csv')) ranked" +
    " WHERE rn <= 2 ORDER BY region, amount DESC",
));

// The same rows with QUALIFY, which filters on the window's result without
// the subquery.
await print(await s.sql(
  "SELECT region, rep, amount FROM read_csv('sales.csv')" +
    " QUALIFY ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) <= 2" +
    " ORDER BY region, amount DESC",
));

s.close();
