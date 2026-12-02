// The form komira does not have yet: the quartiles the interquartile-range
// rule needs, from quantile_cont (komira-ai/komira#2367). It must fail with
// the line of probe_quantile.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
try {
  await (await s.sql(
    "SELECT quantile_cont(total, 0.25) AS q1 FROM (SELECT 10 AS total UNION ALL SELECT 95) AS orders",
  )).toArrow();
} finally {
  s.close();
}
