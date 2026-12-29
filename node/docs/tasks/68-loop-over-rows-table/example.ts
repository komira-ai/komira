import { writeFileSync } from "node:fs";

import { Session, col, scanCsv } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,200\n");

const s = new Session();
const orders = scanCsv("orders.csv", { session: s });

// Read the rows into an apache-arrow Table, then loop over it: each row is an
// object keyed by column name. An integer column gives a bigint, which a
// template string writes without its n.
const table = await (await orders.sort("order_id").collect()).toArrow();
for (const row of table) {
  console.log(`${row["order_id"]} ${row["customer"]} ${row["amount"]}`);
}

// for await hands over the answer's record batches one at a time, each as
// apache-arrow data, and each batch's rows are looped over the same way.
for await (const batch of await orders.select("customer", "amount").sort("customer").collect()) {
  for (const row of batch) {
    console.log(`${row["customer"]}: ${row["amount"]}`);
  }
}

// An answer with no row: the loop body never runs.
let seen = 0;
for await (const batch of await orders.filter(col("amount").gt(1000)).collect()) {
  for (const _row of batch) {
    seen += 1;
  }
}
console.log(`rows over 1000: ${seen}`);

s.close();
