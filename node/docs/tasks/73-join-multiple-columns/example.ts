import { writeFileSync } from "node:fs";

import { len, scanCsv, type Result } from "@komira-ai/komira";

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

const sales = scanCsv("sales.csv");
const prices = scanCsv("prices.csv");

// Put every key in on. The inner join drops west pear and north apple, which
// have no partner.
await print(
  await sales
    .join(prices, { on: ["region", "product"] })
    .sort(["region", "product"])
    .select("region", "product", "units", "price")
    .collect(),
);

// Keys spelled differently on the two sides go in leftOn and rightOn, in the
// same order.
await print(
  await sales
    .join(prices, { leftOn: ["region", "product"], rightOn: ["region", "product"] })
    .sort(["region", "product"])
    .select("region", "product", "units", "price")
    .collect(),
);

// A left join on both keys keeps every sale: west pear's price is NULL.
await print(
  await sales
    .join(prices, { on: ["region", "product"], how: "left" })
    .sort(["region", "product"])
    .select("region", "product", "units", "price")
    .collect(),
);

// On product alone, each sale matches the price of every region that sells
// it: 2 apple sales times 3 apple prices, plus 2 pear sales times 1, is 8.
await print(await sales.join(prices, { on: "product" }).select(len().alias("n")).collect());
