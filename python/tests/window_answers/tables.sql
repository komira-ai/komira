-- The tables of the frame window answers (README.md), written by the pinned
-- DuckDB. Every frame program in test_frame_window_answers.py and
-- test_pl_window_answers.py reads one of these files.
--
-- events.parquet: events of users, out of order.
--   id      BIGINT        the row's number, the tie-break of the frames' sort
--   user_id BIGINT        the group key; NULL on two rows (ids 14 and 15)
--   ts      TIMESTAMP     microseconds; ids 5 and 6 tie; id 11 is NULL; ids 16
--                         and 17 hold fractions of a second
--   tms     TIMESTAMP_MS  ts in milliseconds
--   x       BIGINT        a number to sum; NULL on ids 2 and 13
-- User 2's gaps are exactly 30 minutes (id 8) and 30 minutes and a second
-- (id 9), the edge of "a gap of more than 30 minutes".
COPY (
    SELECT
        CAST(id AS BIGINT) AS id,
        CAST(user_id AS BIGINT) AS user_id,
        CAST(ts AS TIMESTAMP) AS ts,
        CAST(ts AS TIMESTAMP_MS) AS tms,
        CAST(x AS BIGINT) AS x
    FROM (VALUES
        (1, 1, TIMESTAMP '2026-09-01 10:30:00', 1),
        (2, 1, TIMESTAMP '2026-09-01 09:00:00', NULL),
        (3, 1, TIMESTAMP '2026-09-01 09:25:00', 2),
        (4, 1, TIMESTAMP '2026-09-01 09:10:00', 3),
        (5, 1, TIMESTAMP '2026-09-01 10:31:00', 4),
        (6, 1, TIMESTAMP '2026-09-01 10:31:00', 5),
        (7, 2, TIMESTAMP '2026-09-01 12:00:00', 6),
        (8, 2, TIMESTAMP '2026-09-01 12:30:00', 7),
        (9, 2, TIMESTAMP '2026-09-01 13:00:01', 8),
        (10, 3, TIMESTAMP '2026-09-02 08:00:00', 9),
        (11, 4, NULL, 10),
        (12, 4, TIMESTAMP '2026-09-03 00:00:00', 11),
        (13, 4, TIMESTAMP '2026-09-03 00:45:00', NULL),
        (14, NULL, TIMESTAMP '2026-09-01 11:00:00', 12),
        (15, NULL, TIMESTAMP '2026-09-01 11:40:00', 13),
        (16, 5, TIMESTAMP '2026-09-04 23:59:59.5', 14),
        (17, 5, TIMESTAMP '2026-09-05 00:00:00.25', 15)
    ) AS t(id, user_id, ts, x)
) TO 'events.parquet' (FORMAT parquet);

-- empty_events.parquet: the columns of events.parquet and no row.
COPY (FROM read_parquet('events.parquet') WHERE false) TO 'empty_events.parquet' (FORMAT parquet);

-- sales.parquet: values to rank.
--   id  BIGINT   the row's number, the tie-break of rank(method="first")
--   g   VARCHAR  the group key: 'a' holds a three-way tie (10) and a two-way
--                tie (20) and a NULL; 'b' two NULLs; 'c' one row; 'd' only a
--                NULL; one row has a NULL key (id 11)
--   v   BIGINT   the value ranked
COPY (
    SELECT CAST(id AS BIGINT) AS id, CAST(g AS VARCHAR) AS g, CAST(v AS BIGINT) AS v
    FROM (VALUES
        (1, 'a', 10),
        (2, 'a', 20),
        (3, 'a', 10),
        (4, 'a', NULL),
        (5, 'a', 30),
        (6, 'a', 20),
        (7, 'b', 5),
        (8, 'b', NULL),
        (9, 'b', NULL),
        (10, 'c', 7),
        (11, NULL, 10),
        (12, 'd', NULL),
        (13, 'a', 10)
    ) AS t(id, g, v)
) TO 'sales.parquet' (FORMAT parquet);

-- empty_sales.parquet: the columns of sales.parquet and no row.
COPY (FROM read_parquet('sales.parquet') WHERE false) TO 'empty_sales.parquet' (FORMAT parquet);
