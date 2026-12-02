import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Four small tables: orders point at customers and products, customers at
// regions.
writeFileSync("orders.csv", "order_id,customer_id,product_id,qty\n1,1,10,2\n2,2,11,1\n3,1,11,3\n4,3,10,1\n");
writeFileSync("customers.csv", "customer_id,name,region_id\n1,Ana,100\n2,Bo,200\n3,Cy,100\n");
writeFileSync("products.csv", "product_id,product\n10,pen\n11,ink\n");
writeFileSync("regions.csv", "region_id,region\n100,north\n200,south\n");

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

// One JOIN ... ON per extra table, each joined to a table already named.
// read_csv reads each file in the query itself.
const joins =
  " FROM read_csv('orders.csv') AS o" +
  " JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id" +
  " JOIN read_csv('products.csv') AS p ON o.product_id = p.product_id" +
  " JOIN read_csv('regions.csv') AS r ON c.region_id = r.region_id";

await print(await s.sql("SELECT order_id, name, product, region, qty" + joins + " ORDER BY order_id"));

// The joined rows are a table like any other: here, the units sold per
// region and product.
await print(await s.sql(
  "SELECT region, product, sum(qty) AS units" + joins +
    " GROUP BY region, product ORDER BY region, product",
));

s.close();
