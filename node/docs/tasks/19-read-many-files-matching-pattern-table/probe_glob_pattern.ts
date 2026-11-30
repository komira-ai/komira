// The form komira does not have yet: one name with a wildcard that reads
// every CSV file it matches (komira-ai/komira#2385). It must fail with the
// line of probe_glob_pattern.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("sales_jan.csv", "id,amt\n1,25\n");
writeFileSync("sales_feb.csv", "id,amt\n2,15\n");

const s = new Session();
await (await s.sql("SELECT count(*) AS n FROM read_csv('sales_*.csv')")).toArrow();
s.close();
