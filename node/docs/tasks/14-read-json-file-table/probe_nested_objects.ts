// The form komira does not have yet: read records with a nested object as a
// struct column (komira-ai/komira#2338). It must fail with the line of
// probe_nested_objects.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("orders.jsonl", '{"id": 1, "user": {"name": "ana"}}\n');

const s = new Session();
await (await s.sql("SELECT * FROM read_json('orders.jsonl')")).toArrow();
s.close();
