// The form komira does not have yet: skip the lines above the header of a CSV,
// with read_csv's skip option as DuckDB spells it (komira-ai/komira#2365). It
// must fail with the line of probe_skip_lines.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("notes.csv", "exported by the till\nid,name\n1,Ana\n2,Bo\n");

const s = new Session();
await (await s.sql("SELECT * FROM read_csv('notes.csv', skip = 1)")).toArrow();
s.close();
