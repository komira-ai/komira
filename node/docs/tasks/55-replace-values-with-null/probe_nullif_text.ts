// The form komira does not have yet: NULLIF over a text column. It must fail
// with the line of probe_nullif_text.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("contacts.csv", "name,city\nBo,N/A\n");

const s = new Session();
try {
  await (await s.sql("SELECT name, NULLIF(city, 'N/A') AS city FROM read_csv('contacts.csv')")).toArrow();
} finally {
  s.close();
}
