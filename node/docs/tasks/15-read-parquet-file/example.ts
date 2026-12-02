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

// A small Parquet file to read, made by COPY over a query of literal rows.
// NULLIF(0, 0) is an integer NULL, which Parquet stores as a null.
await print(await s.sql(
  "COPY (SELECT 3 AS id, 'Cy' AS name, NULLIF(0, 0) AS score" +
    " UNION ALL SELECT 1, 'Ana', 9 UNION ALL SELECT 2, 'Bo', 7)" +
    " TO 'people.parquet' (FORMAT parquet)",
));

// read_parquet names the file in the query. A null in the file reads as NULL.
await print(await s.sql("SELECT * FROM read_parquet('people.parquet') ORDER BY id"));

// Choose the columns in the SELECT list.
await print(await s.sql("SELECT name FROM read_parquet('people.parquet') ORDER BY name"));

// A file name in FROM reads it too.
await print(await s.sql("SELECT count(*) AS n FROM 'people.parquet'"));

s.close();
