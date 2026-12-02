// The form komira does not have yet: komira writes the file into the
// database itself, after ATTACH ... (TYPE sqlite) and INSERT INTO ... SELECT
// (komira-ai/komira#2335). It must fail with the line of
// probe_native_attach.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("sales.csv", "id,region,cents\n1,north,120\n2,south,340\n");

const s = new Session();
await (await s.sql("ATTACH 'sales.db' AS db (TYPE sqlite)")).toArrow();
await (await s.sql(
  "INSERT INTO db.sales SELECT id, region, cents FROM read_csv('sales.csv') WHERE cents > 0",
)).toArrow();
s.close();
