// The form komira does not have yet: call a function of your own on a column.
// It must fail with the line of probe_user_function.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("items.csv", "name,price\nana,1050\nbo,325\n");

const s = new Session();
try {
  await s.sql("SELECT name, shout(name) AS loud FROM read_csv('items.csv') ORDER BY name");
} finally {
  s.close();
}
