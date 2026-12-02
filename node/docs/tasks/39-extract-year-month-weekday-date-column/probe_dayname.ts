// The form komira does not have yet: the weekday as a name in SQL, with
// dayname() (komira-ai/komira#2393). It must fail with the line of
// probe_dayname.error.txt.
import { Session } from "@komira-ai/komira";

const s = new Session();
await (await s.sql("SELECT dayname(DATE '2026-10-01') AS name")).toArrow();
s.close();
