-- The input tables of the cases (README.md); sql/write_parquet.sql writes them
-- as Parquet. Every case reads these tables and no others.
CREATE TABLE dates (
    k BIGINT, a DATE, b DATE, ta TIMESTAMP, tb TIMESTAMP,
    s BIGINT, ms BIGINT, d BIGINT);
INSERT INTO dates VALUES
    (1, DATE '2028-01-30', DATE '2028-02-02', TIMESTAMP '2028-01-30 08:00:00', TIMESTAMP '2028-02-02 09:30:00.5', 1788220800, 1788220800123, 21184),
    (2, DATE '2028-02-28', DATE '2028-03-01', TIMESTAMP '1969-12-31 23:59:59.5', TIMESTAMP '1970-01-01 00:00:00', -1, -1, -1),
    (3, DATE '2027-12-30', DATE '2028-01-03', TIMESTAMP '2028-02-29 23:59:59.999999', TIMESTAMP '2028-03-01 00:00:00', 0, 0, 0),
    (4, DATE '2028-03-05', DATE '2028-03-05', TIMESTAMP '2026-09-01 12:00:00', TIMESTAMP '2026-09-01 11:59:59', 1788438896, 1788438896007, 2147483),
    (5, NULL, DATE '2028-01-01', NULL, TIMESTAMP '2028-01-01 00:00:00', NULL, NULL, NULL),
    (6, DATE '1969-12-31', NULL, TIMESTAMP '1960-06-15 10:20:30.25', NULL, -86401, -86400001, -719162);

CREATE TABLE texts (k BIGINT, us VARCHAR, iso VARCHAR, day VARCHAR);
INSERT INTO texts VALUES
    (1, '09/15/2026', '2026-09-15', '2026-09-15'),
    (2, '02/29/2028', '2028-02-29 23:59:59', '2028-02-29'),
    (3, '12/31/1969', '1969-12-31T23:59:59.5', '1969-12-31'),
    (4, '01/01/2028', '2028-01-01 00:00:00.000001', '2028-01-01'),
    (5, NULL, NULL, NULL);

-- Texts that do not parse beside ones that do: a month 13, a February 30, an
-- empty string, a word, a time of 24:00:00 and a minute of 61.
CREATE TABLE bad (k BIGINT, us VARCHAR, iso VARCHAR);
INSERT INTO bad VALUES
    (1, '09/15/2026', '2026-09-15 10:11:12.5'),
    (2, '13/01/2027', '2026-13-01'),
    (3, '02/30/2028', '2028-02-30'),
    (4, '', ''),
    (5, 'abc', 'abc'),
    (6, '1/2/2028', '2026-09-15T10:11:12'),
    (7, '09-15-2026', '2026-09-15 24:00:00'),
    (8, NULL, NULL),
    (9, '12/31/1969', '2026-09-15 10:61:00');

CREATE TABLE empty (
    k BIGINT, a DATE, b DATE, ta TIMESTAMP, tb TIMESTAMP,
    s BIGINT, ms BIGINT, d BIGINT);
CREATE TABLE empty_texts (k BIGINT, us VARCHAR, iso VARCHAR, day VARCHAR);
