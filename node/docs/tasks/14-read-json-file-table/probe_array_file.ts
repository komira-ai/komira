// The form komira does not have yet: read a file that is one JSON array of
// records (komira-ai/komira#2338). It must fail with the line of
// probe_array_file.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("records.json", '[{"id": 1, "name": "ana"}, {"id": 2, "name": "bo"}]');

const s = new Session();
await (await s.sql("SELECT * FROM read_json('records.json', format='array')")).toArrow();
s.close();
