import { Session } from "@komira-ai/komira";

const s = new Session();

// Events as (user, time), out of order, written by COPY to a Parquet file so
// that ts is a timestamp column; make_timestamp(y, m, d, h, mi, s) makes a
// timestamp from its parts. registerParquet names the file as a table.
await (await s.sql(
  "COPY (SELECT 1 AS user_id, make_timestamp(2026, 9, 1, 10, 30, 0) AS ts" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 0, 0)" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 25, 0)" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 9, 10, 0)" +
    " UNION ALL SELECT 1, make_timestamp(2026, 9, 1, 10, 31, 0)" +
    " UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 12, 0, 0)" +
    " UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 12, 30, 0)" +
    " UNION ALL SELECT 2, make_timestamp(2026, 9, 1, 13, 0, 1)" +
    " UNION ALL SELECT 3, make_timestamp(2026, 9, 2, 8, 0, 0))" +
    " TO 'events.parquet' (FORMAT parquet)",
)).toArrow();
await s.registerParquet("events", "events.parquet");

// A new session starts when the gap to the user's previous event is over 30
// minutes (1800 seconds). One CTE per step: seconds since a fixed start, the
// previous event's seconds, a 1/0 flag for "starts a session", and the
// running sum of the flag, which numbers the sessions.
const SESSIONS = `
WITH a AS (
  SELECT user_id, ts, date_diff('second', TIMESTAMP '2026-09-01 00:00:00', ts) AS secs
  FROM events
), b AS (
  SELECT user_id, ts, secs,
    lag(secs) OVER (PARTITION BY user_id ORDER BY secs) AS prev_secs
  FROM a
), c AS (
  SELECT user_id, ts, secs,
    CASE WHEN prev_secs IS NULL OR secs - prev_secs > 1800 THEN 1 ELSE 0 END AS is_new
  FROM b
)
SELECT user_id, ts,
  sum(is_new) OVER (PARTITION BY user_id ORDER BY secs
    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS session_no
FROM c
ORDER BY user_id, secs
`;

// A row gives a timestamp as its milliseconds since the Unix epoch (UTC):
// toISOString writes it, and its first 19 characters are the date and time.
console.log("user_id\tts\tsession_no");
for (const row of await (await s.sql(SESSIONS)).toArrow()) {
  const ts = new Date(Number(row["ts"])).toISOString().slice(0, 19).replace("T", " ");
  console.log(`${String(row["user_id"])}\t${ts}\t${String(row["session_no"])}`);
}

s.close();
