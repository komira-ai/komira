import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A CSV file to query.
writeFileSync("sales.csv", "id,region,amount\n1,east,120\n2,west,80\n3,east,45\n4,north,200\n5,west,150\n");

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

// A Parquet file to query, made by COPY over a query of literal rows.
await print(await s.sql(
  "COPY (SELECT 'east' AS region, 100 AS target" +
    " UNION ALL SELECT 'west', 100 UNION ALL SELECT 'north', 150)" +
    " TO 'targets.parquet' (FORMAT parquet)",
));

// The file's name in FROM: the reader is chosen by its extension.
await print(await s.sql(
  "SELECT region, count(*) AS orders, min(amount) AS smallest, max(amount) AS biggest" +
    " FROM 'sales.csv' GROUP BY region ORDER BY region",
));

// read_parquet and read_csv name the reader.
await print(await s.sql("SELECT * FROM read_parquet('targets.parquet') ORDER BY region"));

// registerParquet registers a Parquet file as a table, by a name of your
// choosing; join it with a CSV file read in the query.
await s.registerParquet("targets", "targets.parquet");
await print(await s.sql(
  "SELECT s.id AS id, s.region AS region, s.amount AS amount, t.target AS target" +
    " FROM read_csv('sales.csv') AS s JOIN targets AS t ON s.region = t.region" +
    " WHERE s.amount > t.target ORDER BY s.id",
));

// A table that is no file: WITH names a query, and the next query reads it.
await print(await s.sql(
  "WITH big AS (SELECT id, amount FROM 'sales.csv' WHERE amount > 100)" +
    " SELECT id, amount FROM big ORDER BY id",
));

s.close();
