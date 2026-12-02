// The form komira does not have yet: round to a number of digits in SQL,
// round(x, 1) (komira-ai/komira#2381). It must fail with the line of
// probe_round_digits.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
try {
  await (await s.sql("SELECT round(16.666, 1) AS pct")).toArrow();
} finally {
  s.close();
}
