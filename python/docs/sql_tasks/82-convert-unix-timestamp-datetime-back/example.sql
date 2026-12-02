-- The input file, made by COPY over a query of literal rows: the same
-- three instants as Unix seconds and as Unix milliseconds.
COPY (
  SELECT 1788220800 AS unix_s, 1788220800123 AS unix_ms
  UNION ALL SELECT 1788224461, 1788224461500
  UNION ALL SELECT 1788438896, 1788438896007
) TO 'events.csv' (FORMAT csv, HEADER true);

-- Seconds to TIMESTAMP: make_timestamp counts microseconds since the Unix
-- epoch. The outer query prints the timestamp's parts.
SELECT unix_s, year(ts) AS year, month(ts) AS month, day(ts) AS day,
  hour(ts) AS hour, minute(ts) AS minute, second(ts) AS second
FROM (SELECT unix_s, make_timestamp(unix_s * 1000000) AS ts FROM read_csv('events.csv'))
ORDER BY unix_s;

-- Milliseconds to TIMESTAMP: make_timestamp_ms counts milliseconds.
-- millisecond(ts) is the seconds and the milliseconds of the minute, in
-- milliseconds.
SELECT unix_ms, hour(ts) AS hour, minute(ts) AS minute, millisecond(ts) AS millisecond
FROM (SELECT unix_ms, make_timestamp_ms(unix_ms) AS ts FROM read_csv('events.csv'))
ORDER BY unix_ms;

-- Back: the units from the Unix epoch, make_timestamp(0) kept in a
-- column, to the timestamp.
SELECT unix_s, date_diff('second', origin, ts) AS back_s,
  unix_ms, date_diff('millisecond', origin, ts_ms) AS back_ms
FROM (
  SELECT unix_s, unix_ms, make_timestamp(0) AS origin,
    make_timestamp(unix_s * 1000000) AS ts, make_timestamp_ms(unix_ms) AS ts_ms
  FROM read_csv('events.csv')
)
ORDER BY unix_s;
