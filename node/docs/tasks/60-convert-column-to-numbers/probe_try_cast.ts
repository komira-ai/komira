// The form komira does not have yet: TRY_CAST in SQL, which turns text that
// is not a number into NULL (komira-ai/komira#2402). It must fail with the
// line of probe_try_cast.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
try {
  await (await s.sql("SELECT TRY_CAST('oops' AS BIGINT) AS n")).toArrow();
} finally {
  s.close();
}
