// The form komira does not have yet: read_csv's nullstr option, which reads a
// placeholder spelling as NULL. It must fail with the line of
// probe_read_nullstr.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("contacts.csv", "name,city\nBo,N/A\n");

const s = new Session();
try {
  await (await s.sql("SELECT * FROM read_csv('contacts.csv', nullstr = 'N/A')")).toArrow();
} finally {
  s.close();
}
