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

-- The events table the text and temporal programs read (node/tests/frame_programs.ts,
-- EVENTS_COLUMNS), written as events.parquet: labels with whitespace at
-- either end (a space, a tab), of mixed case and with and without a `-`;
-- dates and times whose differences are whole and fractional seconds and
-- days, a leap day, a week and a month boundary; the dates and times again as
-- ISO text (with a `T` and with a space, with and without a fraction); and
-- day/month/year text of which some is not a date (a word, February 31st).
-- Row 5 is NULL in every column but id and label.
CREATE TABLE events (id BIGINT, label VARCHAR, day DATE, due DATE, "at" TIMESTAMP, ends TIMESTAMP,
    day_text VARCHAR, at_text VARCHAR, maybe_text VARCHAR);
INSERT INTO events VALUES
    (1, '  North Gate ', DATE '2026-09-01', DATE '2026-09-30', TIMESTAMP '2026-09-01 08:30:00',
        TIMESTAMP '2026-09-03 10:30:00.5', '2026-09-01', '2026-09-01 08:30:00', '30/09/2026'),
    (2, 'south-east', DATE '2026-10-15', DATE '2026-10-15', TIMESTAMP '2026-10-15 23:59:59.25',
        TIMESTAMP '2026-10-16 00:00:01', '2026-10-15', '2026-10-15T23:59:59.25', '15/10/2026'),
    (3, 'EAST', DATE '2026-12-31', DATE '2027-01-04', TIMESTAMP '2026-12-31 12:00:00',
        TIMESTAMP '2027-01-02 11:59:59', '2026-12-31', '2026-12-31 12:00:00.000001', 'bad'),
    (4, NULL, DATE '2027-02-28', NULL, TIMESTAMP '2027-02-28 00:00:00',
        TIMESTAMP '2027-03-01 06:00:00', '2027-02-28', '2027-02-28T00:00:00', '31/02/2027'),
    (5, 'west-far-west', NULL, NULL, NULL, NULL, NULL, NULL, NULL),
    (6, ' ' || chr(9) || 'south ', DATE '2028-02-29', DATE '2028-03-01', TIMESTAMP '2028-02-29 18:45:30.75',
        TIMESTAMP '2028-02-29 18:45:30.75', '2028-02-29', '2028-02-29 18:45:30.75', '29/02/2028');
COPY (FROM events ORDER BY id) TO 'events.parquet' (FORMAT parquet);

-- The amounts table the casts from a decimal and from text read
-- (node/tests/frame_programs.ts, AMOUNTS_COLUMNS), written as amounts.parquet:
-- prices of either sign, a zero and one that no double holds exactly; whole
-- numbers as text beside a fraction, a leading space, an empty text and one
-- past int32; and decimal numbers as text in each form a cast reads (an
-- exponent, a bare point at either end, inf, nan) beside a hexadecimal one it
-- does not. Rows 1 to 3 hold only text both casts read.
CREATE TABLE amounts (id BIGINT, price DECIMAL(10, 2), count_text VARCHAR, value_text VARCHAR);
INSERT INTO amounts VALUES
    (1, 19.99, '42', '3.5'),
    (2, 0.01, '-7', '1e3'),
    (3, -5.25, '+08', '.5'),
    (4, NULL, '2.5', 'inf'),
    (5, 12345678.90, ' 5', '0x1F'),
    (6, 100.00, '', 'nan'),
    (7, 0.00, NULL, NULL),
    (8, 7.10, '99999999999', '-2.');
COPY (FROM amounts ORDER BY id) TO 'amounts.parquet' (FORMAT parquet);
