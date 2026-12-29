import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// West pear has no price, and north apple has no sales.
writeFileSync("sales.csv", "region,product,units\neast,apple,10\neast,pear,5\nwest,apple,7\nwest,pear,3\n");
writeFileSync("prices.csv", "region,product,price\neast,apple,2\neast,pear,4\nwest,apple,3\nnorth,apple,9\n");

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

// Put every key in ON, joined with AND. The inner join drops west pear and
// north apple, which have no partner.
await print(await s.sql(
  "SELECT s.region AS region, s.product AS product, s.units AS units, p.price AS price" +
    " FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p" +
    " ON s.region = p.region AND s.product = p.product ORDER BY s.region, s.product",
));

// Keys spelled alike on both sides can go in USING, which keeps one copy of
// each.
await print(await s.sql(
  "SELECT region, product, units, price" +
    " FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p" +
    " USING (region, product) ORDER BY region, product",
));

// A LEFT JOIN on both keys keeps every sale: west pear's price is NULL.
await print(await s.sql(
  "SELECT s.region AS region, s.product AS product, s.units AS units, p.price AS price" +
    " FROM read_csv('sales.csv') AS s LEFT JOIN read_csv('prices.csv') AS p" +
    " ON s.region = p.region AND s.product = p.product ORDER BY s.region, s.product",
));

// On product alone, each sale matches the price of every region that sells
// it: 2 apple sales times 3 apple prices, plus 2 pear sales times 1, is 8.
await print(await s.sql(
  "SELECT count(*) AS n FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p" +
    " ON s.product = p.product",
));

s.close();
