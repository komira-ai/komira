import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

// The form komira does not have yet: the || operator. It must fail with the
// line of probe_pipe_operator.error.txt.
writeFileSync("people.csv", "id,first,last\n1,Ana,Diaz\n");
const s = new Session();
await (await s.sql("SELECT first || ' ' || last AS name FROM read_csv('people.csv')")).toArrow();
s.close();
