// The form komira does not have yet: the median of a column
// (komira-ai/komira#2367). It must fail with the line of
// probe_median.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("prices.csv", "item,price\na,10\nb,20\nc,30\n");

const s = new Session();
await (await s.sql("SELECT median(price) AS median FROM read_csv('prices.csv')")).toArrow();
s.close();
