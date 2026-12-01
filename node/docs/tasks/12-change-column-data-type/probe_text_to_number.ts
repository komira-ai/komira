import { Session } from "@komira-ai/komira";

// Text to a number: a CAST from a string to BIGINT.
const s = new Session();
await (await s.sql("SELECT CAST('12' AS BIGINT) AS id")).toArrow();
s.close();
