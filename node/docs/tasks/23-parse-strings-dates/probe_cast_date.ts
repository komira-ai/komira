// The form komira does not have yet: parsing text into a date in SQL, with
// CAST(<text> AS DATE) (komira-ai/komira#2366). It must fail with the line
// of probe_cast_date.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
await (await s.sql("SELECT CAST('2026-09-15' AS DATE) AS shipped")).toArrow();
s.close();
