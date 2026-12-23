-- The trips table every frame program reads (node/tests/frame_programs.ts,
-- TRIPS_COLUMNS), written as trips.parquet. Its values are shaped so that
-- each program's answer is exact in binary floating point (every fare and
-- tip is a multiple of 0.25, and each zone's fares have a variance with no
-- rounding), so the engine and DuckDB cannot differ by the order they add
-- in; a zone of nulls only (east), a zone of one fare (west), a NULL zone, a
-- NULL passengers and a negative one, and NULLs of every column but id.
CREATE TABLE trips (id BIGINT, zone VARCHAR, fare DOUBLE, passengers INTEGER, tip FLOAT, paid BOOLEAN);
INSERT INTO trips VALUES
    (1, 'north', 10.0, 1, 1.5, true),
    (2, 'north', 12.0, 2, 0.5, false),
    (3, 'north', 14.0, 3, NULL, true),
    (4, 'south', 20.5, 1, 2.25, true),
    (5, 'south', 8.5, 4, 0.0, NULL),
    (6, 'south', NULL, 2, 1.0, false),
    (7, NULL, 9.0, 5, 0.75, true),
    (8, NULL, 11.0, NULL, NULL, false),
    (9, 'east', NULL, 3, 0.25, NULL),
    (10, 'east', NULL, -3, 3.5, false),
    (11, 'west', 16.0, 2, 4.0, true),
    (12, 'north', NULL, 6, 1.5, true);
COPY (FROM trips ORDER BY id) TO 'trips.parquet' (FORMAT parquet);
