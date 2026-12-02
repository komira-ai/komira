// The form komira does not have yet: add an INTERVAL to a date column in SQL
// (komira-ai/komira#2388). It must fail with the line of
// probe_column_plus_interval.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("orders.csv", "id,order_date,ship_date\n1,2027-01-30,2027-02-12\n");

const s = new Session();
try {
  await (await s.sql(
    "SELECT id FROM read_csv('orders.csv') WHERE ship_date > order_date + INTERVAL '7' DAY",
  )).toArrow();
} finally {
  s.close();
}
