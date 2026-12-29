-- The tables of the range-join and between cases (README.md): readings, each
-- with a value to place, and bands, each a range from lo to hi, both ends
-- given as columns. A reading with no value, a band with no lower or no upper
-- bound, a band with no name, bands that overlap (mid and wide), readings on a
-- bound (0 and 10 on a lower one, 19 and 29 on an upper one), a reading in no
-- band (5's 40 is only in the band of no name), and the same column name on
-- both sides (id). no_readings and no_bands have the same columns and no rows.
CREATE TABLE readings (id BIGINT, reading BIGINT, level DOUBLE);
INSERT INTO readings VALUES
    (1, 5, 0.5),
    (2, 10, 1.0),
    (3, 19, 19.5),
    (4, 25, 2.5),
    (5, 40, NULL),
    (6, NULL, 3.0),
    (7, 0, -1.0),
    (8, 29, 29.0),
    (9, 15, 12.0);
CREATE TABLE bands (id BIGINT, band VARCHAR, lo BIGINT, hi BIGINT);
INSERT INTO bands VALUES
    (1, 'low', 0, 9),
    (2, 'mid', 10, 19),
    (3, 'high', 20, 29),
    (4, 'wide', 12, 22),
    (5, 'open', NULL, 50),
    (6, NULL, 35, 45),
    (7, 'top', 60, NULL);
CREATE TABLE no_readings AS FROM readings WHERE false;
CREATE TABLE no_bands AS FROM bands WHERE false;
