// The form komira does not have yet: komira writes the rows into the
// database table itself, with INSERT INTO ... SELECT (komira-ai/komira#2335).
// It must fail with the line of probe_native_insert.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("events.jsonl", '{"id": 1, "name": "ana"}\n');

const s = new Session();
await (await s.sql("INSERT INTO events_copy SELECT id, name FROM read_json('events.jsonl')")).toArrow();
s.close();
