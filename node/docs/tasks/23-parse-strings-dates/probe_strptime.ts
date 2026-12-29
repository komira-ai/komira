// The form komira does not have yet: parsing text with a format string in
// SQL, with strptime (komira-ai/komira#2366). It must fail with the line of
// probe_strptime.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
await (await s.sql("SELECT strptime('09/15/2026', '%m/%d/%Y') AS shipped")).toArrow();
s.close();
