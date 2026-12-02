// The form komira does not have yet: the PIVOT statement, whose new columns
// are the values found in the data. It must fail with the line of
// probe_pivot_statement.error.txt.
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("scores.csv", "name,quarter,score\nAna,q1,10\nAna,q2,20\n");

const s = new Session();
try {
  await (await s.sql("PIVOT read_csv('scores.csv') ON quarter USING max(score)")).toArrow();
} finally {
  s.close();
}
