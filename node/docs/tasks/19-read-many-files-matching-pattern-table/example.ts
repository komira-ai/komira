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

// One Parquet file per month, all with the same columns, made by COPY over a
// query of literal rows, and a Parquet file that does not match the pattern.
await print(await s.sql(
  "COPY (SELECT 1 AS id, 'a' AS name, 25 AS amt UNION ALL SELECT 2, 'b', 35)" +
    " TO 'sales_jan.parquet' (FORMAT parquet)",
));
await print(await s.sql(
  "COPY (SELECT 3 AS id, 'c' AS name, 15 AS amt UNION ALL SELECT 4, 'd', 10)" +
    " TO 'sales_feb.parquet' (FORMAT parquet)",
));
await print(await s.sql(
  "COPY (SELECT 5 AS id, 'e' AS name, 5 AS amt UNION ALL SELECT 6, 'f', 45)" +
    " TO 'sales_mar.parquet' (FORMAT parquet)",
));
await print(await s.sql(
  "COPY (SELECT 9 AS id, 'skip' AS name, 90 AS amt) TO 'notes.parquet' (FORMAT parquet)",
));

// The same rows in CSV files.
writeFileSync("sales_jan.csv", "id,name,amt\n1,a,25\n2,b,35\n");
writeFileSync("sales_feb.csv", "id,name,amt\n3,c,15\n4,d,10\n");
writeFileSync("sales_mar.csv", "id,name,amt\n5,e,5\n6,f,45\n");

// Parquet: the pattern goes in the path, and every file it matches reads as
// one table. notes.parquet does not match.
await print(await s.sql(
  "SELECT id, name, amt FROM read_parquet('./sales_*.parquet') ORDER BY id",
));

// The files read as one table, so an aggregate runs over all of them.
await print(await s.sql(
  "SELECT count(*) AS n, sum(amt) AS total FROM read_parquet('./sales_*.parquet')",
));

// A pattern registers as one table too.
await s.registerParquet("sales", "./sales_*.parquet");
await print(await s.sql("SELECT count(*) AS n FROM sales"));

// CSV has no pattern yet: name each file and stack them with UNION ALL.
await print(await s.sql(
  "SELECT id, name, amt FROM (" +
    "SELECT id, name, amt FROM read_csv('sales_jan.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('sales_feb.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('sales_mar.csv')" +
    ") AS months ORDER BY id",
));

s.close();
