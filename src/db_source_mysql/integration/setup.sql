-- The tables of db_source_mysql_integration, in the database `komira`. The
-- test runs this file as the server's `--init-file` while `mysqld
-- --initialize-insecure` makes the data directory, after the statements that
-- make the test's login (my_server.mojo), so the tables exist before the
-- server takes a connection. Every table is read both by komira's scan kinds
-- and by the pinned DuckDB's mysql extension (duckdb_answers.sql).

CREATE DATABASE komira;

USE komira;

-- A TIMESTAMP literal is read in the session's zone: UTC, as the server runs.
SET SESSION time_zone = '+00:00';

-- types: one column for every row of the MySQL type table of
-- docs/design/database_source.md. Row 1 ordinary values; row 2 the lower
-- limits; row 3 a NULL in every column but id; row 4 the upper limits; row 5
-- the empty values, a value shorter than its CHAR or BINARY, and the far
-- ends of the date and time ranges.
CREATE TABLE types (
    id int PRIMARY KEY,
    c_bool tinyint(1),
    c_bit1 bit(1),
    c_int8 tinyint,
    c_int16 smallint,
    c_int24 mediumint,
    c_int32 int,
    c_int64 bigint,
    c_uint8 tinyint unsigned,
    c_uint16 smallint unsigned,
    c_uint24 mediumint unsigned,
    c_uint32 int unsigned,
    c_uint64 bigint unsigned,
    c_float float,
    c_double double,
    c_dec_10_2 decimal(10, 2),
    c_dec_38_5 decimal(38, 5),
    c_char char(3),
    c_varchar varchar(5),
    c_tinytext tinytext,
    c_text text,
    c_mediumtext mediumtext,
    c_longtext longtext,
    c_binary binary(3),
    c_varbinary varbinary(5),
    c_tinyblob tinyblob,
    c_blob blob,
    c_mediumblob mediumblob,
    c_longblob longblob,
    c_date date,
    c_datetime datetime(6),
    c_timestamp timestamp(6) NULL,
    c_year year
) ENGINE = InnoDB;

INSERT INTO types VALUES
    (1, 1, b'1', 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 1.5, 2.25, 12345678.90,
     123456789012345678901234567890123.45678,
     'abc', 'héllo', 'tiny', 'text', 'medium', 'long',
     x'616263', x'DEADBEEF', x'01', x'0203', x'04', x'05',
     '2020-02-29', '2020-02-29 12:34:56.789012', '2020-02-29 12:34:56.789012',
     2020),
    (2, 0, b'0', -128, -32768, -8388608, -2147483648, -9223372036854775808,
     0, 0, 0, 0, 0, -3.402823466e38, -1.7976931348623157e308, -99999999.99,
     -999999999999999999999999999999999.99999,
     'é', 'a	tab', 'x', 'y', 'z', 'w',
     x'00FF00', x'00', x'FF', x'00FF', x'FF00', x'00',
     '1000-01-01', '1000-01-01 00:00:00', '1970-01-01 00:00:01', 1901),
    (3, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
     NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
     NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
    (4, 1, b'1', 127, 32767, 8388607, 2147483647, 9223372036854775807,
     255, 65535, 16777215, 4294967295, 18446744073709551615,
     3.402823466e38, 1.7976931348623157e308, 99999999.99,
     999999999999999999999999999999999.99999,
     'ab', 'ab"c''', 'line
feed', '\\', '%', '_',
     x'61', x'0102030405', x'', x'0A', x'5C', x'27',
     '9999-12-31', '9999-12-31 23:59:59.999999', '2038-01-19 03:14:07.999999',
     2155),
    (5, 0, b'0', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1.2345678, 0.1, -0.01,
     0.00001, '', '', '', '', '', '', x'', x'', x'', x'', x'', x'',
     '1969-12-31', '1969-12-31 23:59:59.999999', '1970-01-01 00:00:01.000001',
     0);

-- One table per value komira refuses where DuckDB reads one: a zero date in
-- a DATE, a DATETIME and a TIMESTAMP, a date with a zero month and one with
-- a zero day, and a TINYINT(1) holding a value other than 0 or 1 (a BIT(1)
-- holds nothing else). The session's sql_mode is cleared first: the
-- server's default refuses to store a zero or incomplete date.
SET SESSION sql_mode = '';

CREATE TABLE zero_date (c date) ENGINE = InnoDB;

INSERT INTO zero_date VALUES ('0000-00-00');

CREATE TABLE zero_datetime (c datetime) ENGINE = InnoDB;

INSERT INTO zero_datetime VALUES ('0000-00-00 00:00:00');

CREATE TABLE zero_timestamp (c timestamp NULL) ENGINE = InnoDB;

INSERT INTO zero_timestamp VALUES ('0000-00-00 00:00:00');

CREATE TABLE zero_month (c date) ENGINE = InnoDB;

INSERT INTO zero_month VALUES ('2020-00-01');

CREATE TABLE zero_day (c date) ENGINE = InnoDB;

INSERT INTO zero_day VALUES ('2020-01-00');

CREATE TABLE bool_two (c tinyint(1)) ENGINE = InnoDB;

INSERT INTO bool_two VALUES (2);

SET SESSION sql_mode = DEFAULT;

-- One table per type the design refuses by name, each with one column `c`.
CREATE TABLE refused_json (c json) ENGINE = InnoDB;

CREATE TABLE refused_time (c time) ENGINE = InnoDB;

CREATE TABLE refused_enum (c enum('sad', 'happy')) ENGINE = InnoDB;

CREATE TABLE refused_set (c set('a', 'b')) ENGINE = InnoDB;

CREATE TABLE refused_bit8 (c bit(8)) ENGINE = InnoDB;

CREATE TABLE refused_decimal_65 (c decimal(65, 30)) ENGINE = InnoDB;

CREATE TABLE refused_geometry (c geometry) ENGINE = InnoDB;

CREATE TABLE refused_point (c point) ENGINE = InnoDB;

-- Tables of an engine that gives no consistent snapshot, which a read
-- refuses, and a view, which a read takes. A MEMORY table is empty again
-- once the server restarts, so it holds no row here. The view runs with its
-- reader's privileges: it is made before any login exists.
CREATE TABLE engine_memory (id int) ENGINE = MEMORY;

CREATE TABLE engine_myisam (id int) ENGINE = MyISAM;

INSERT INTO engine_myisam VALUES (1);

CREATE SQL SECURITY INVOKER VIEW types_view AS SELECT id, c_int32, c_varchar FROM types;
