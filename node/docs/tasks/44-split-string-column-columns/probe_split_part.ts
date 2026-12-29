import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

// The form komira does not have yet: split_part, which takes the piece at a
// position of a string split on a separator. It must fail with the line of
// probe_split_part.error.txt.
writeFileSync("people.csv", "id,full_name\n1,Ana Smith\n");
const s = new Session();
await (await s.sql(
  "SELECT id, split_part(full_name, ' ', 1) AS first, split_part(full_name, ' ', 2) AS last" +
    " FROM read_csv('people.csv')",
)).toArrow();
s.close();
