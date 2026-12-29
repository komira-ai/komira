-- The tables of the frame verb cases (python/tests/test_pandas_frame_verbs_duckdb.py
-- and test_polars_frame_verbs_duckdb.py). Each is written as Parquet by the pinned DuckDB
-- (`:tables`), and both komira and every case read those files.
--
-- num:   operands of where, mask, case_when, between, // and % and cut: signed
--        values, a zero divisor, NULLs in every column, an int32 column.
-- seq:   a column with NULLs before, between and after its values, ordered by
--        id, for the fills and interpolate; k splits it in two partitions.
-- sales: long rows for pivot_table, crosstab and polars' pivot: a cell with
--        two rows, a cell whose amounts are all NULL, a region whose amounts are
--        all NULL, a NULL region and a NULL product.
-- wide:  one row per (name, quarter) for pivot, with a NULL score and a NULL
--        name.
-- days:  dates with a NULL, for between with date bounds.
CREATE TABLE num (id BIGINT, a BIGINT, b BIGINT, c INTEGER, x DOUBLE, s VARCHAR);
INSERT INTO num VALUES
    (1, 7, 2, 7, 0.0, 'p'),
    (2, -7, 2, -7, -2.5, 'q'),
    (3, 7, -2, 7, NULL, NULL),
    (4, -7, -2, -7, 1.5, 'p'),
    (5, 0, 3, 0, 5.0, 'r'),
    (6, NULL, 3, NULL, NULL, 'q'),
    (7, 5, 0, 5, 10.0, 'p'),
    (8, 6, NULL, 6, 7.25, NULL);

CREATE TABLE seq (id BIGINT, k VARCHAR, v DOUBLE, n BIGINT, s VARCHAR);
INSERT INTO seq VALUES
    (1, 'x', NULL, NULL, NULL),
    (2, 'x', 2.0, 2, 'a'),
    (3, 'x', NULL, NULL, NULL),
    (4, 'y', NULL, NULL, NULL),
    (5, 'y', 8.0, 8, 'b'),
    (6, 'y', NULL, NULL, NULL),
    (7, 'y', -1.0, -1, 'c'),
    (8, 'x', NULL, NULL, NULL),
    (9, 'y', NULL, NULL, NULL);

CREATE TABLE sales (region VARCHAR, ch VARCHAR, product VARCHAR, amount BIGINT, price DOUBLE);
INSERT INTO sales VALUES
    ('east', 'web', 'pen', 10, 1.5),
    ('east', 'shop', 'pen', 5, 2.0),
    ('east', 'web', 'ink', NULL, 0.5),
    ('west', 'web', 'pen', 7, NULL),
    ('west', 'shop', 'ink', 3, 1.0),
    ('north', 'web', 'ink', NULL, NULL),
    (NULL, 'web', 'pen', 4, 1.0),
    ('south', 'shop', NULL, 6, 2.0),
    ('south', 'web', 'cap', 2, 3.0);

CREATE TABLE wide (name VARCHAR, quarter VARCHAR, score BIGINT);
INSERT INTO wide VALUES
    ('Ana', 'q1', 10),
    ('Ana', 'q2', NULL),
    ('Bo', 'q1', 5),
    ('Bo', 'q3', 7),
    (NULL, 'q1', 1),
    ('Cy', 'q2', 2);

CREATE TABLE days (id BIGINT, d DATE);
INSERT INTO days VALUES
    (1, DATE '2026-09-01'),
    (2, DATE '2026-09-03'),
    (3, DATE '2026-09-05'),
    (4, NULL),
    (5, DATE '2026-09-07'),
    (6, DATE '2026-09-10');
