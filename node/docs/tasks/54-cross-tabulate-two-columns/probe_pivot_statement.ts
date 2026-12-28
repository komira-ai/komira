// The form komira does not have yet: the PIVOT statement, which counts every
// pair of the two columns found in the data. It must fail with the line of
// probe_pivot_statement.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("tickets.csv", "team,priority\nweb,high\napi,low\n");

const s = new Session();
try {
  await (await s.sql("PIVOT read_csv('tickets.csv') ON priority USING count(*)")).toArrow();
} finally {
  s.close();
}
