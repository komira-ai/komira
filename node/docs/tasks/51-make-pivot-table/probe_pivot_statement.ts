// The form komira does not have yet: the PIVOT statement, whose new columns
// are the values found in the data. It must fail with the line of
// probe_pivot_statement.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("sales.csv", "region,product,amount\neast,pen,10\nwest,ink,5\n");

const s = new Session();
try {
  await (await s.sql("PIVOT read_csv('sales.csv') ON product USING sum(amount)")).toArrow();
} finally {
  s.close();
}
