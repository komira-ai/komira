import { writeFileSync } from "node:fs";

import { KomiraError, Session } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n",
);

const QUERY = "SELECT order_id, customer, amount FROM read_csv('orders.csv') WHERE amount > 100 ORDER BY order_id";

const s = new Session();

// A query's answer is a Result, and toArrow() reads it as an apache-arrow Table.
const table = await (await s.sql(QUERY)).toArrow();
const names = table.schema.fields.map((f) => f.name);
console.log(table.numRows, names.join(","));

// A row at a time: each row is an object keyed by column name.
for (const row of table) {
  console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
}

// A column at a time: getChild gives an Arrow Vector, toArray() its values.
for (const n of names) {
  const column = table.getChild(n);
  console.log(n, column === null ? "" : Array.from(column.toArray(), String).join(","));
}

// A Result is read once: reading it again says so.
const result = await s.sql(QUERY);
await result.toArrow();
try {
  await result.toArrow();
} catch (e) {
  if (!(e instanceof KomiraError)) throw e;
  console.log(e.message);
}

// for await hands over a Result's record batches, one at a time.
let rows = 0;
for await (const batch of await s.sql(QUERY)) {
  rows += batch.numRows;
}
console.log(rows);

s.close();
