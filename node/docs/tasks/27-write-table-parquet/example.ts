import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,40\n3,Ana,75\n4,Cy,200\n");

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

// COPY writes a query's rows to one Parquet file and answers how many it
// wrote.
await print(await s.sql(
  "COPY (SELECT order_id, customer, amount FROM read_csv('orders.csv')" +
    " WHERE amount >= 75 ORDER BY order_id)" +
    " TO 'big_orders.parquet' (FORMAT parquet)",
));

// Read the file back to check it: registerParquet names it as a table.
await s.registerParquet("big_orders", "big_orders.parquet");
await print(await s.sql("SELECT * FROM big_orders ORDER BY order_id"));
await print(await s.sql(
  "SELECT customer, sum(amount) AS total FROM big_orders GROUP BY customer ORDER BY customer",
));

// COMPRESSION picks the codec of the file.
await print(await s.sql(
  "COPY (SELECT * FROM big_orders WHERE customer = 'Ana' ORDER BY order_id)" +
    " TO 'ana.parquet' (FORMAT parquet, COMPRESSION zstd)",
));
await print(await s.sql("SELECT * FROM read_parquet('ana.parquet') ORDER BY order_id"));

s.close();
