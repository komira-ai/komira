import { Session } from "@komira-ai/komira";

const s = new Session();

// A pipe-separated file, written the way the task would be done.
await s.sql("COPY (SELECT 1 AS id, 'north' AS region) TO 'out.csv' (FORMAT csv, HEADER true, DELIMITER '|')");

s.close();
