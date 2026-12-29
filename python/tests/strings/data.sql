-- The table the string verbs of test_frame_strings run over, written by the
-- pinned DuckDB to strings.parquet, and the two whitespace sets the cases
-- trim by. Row by row (`id`):
--
--   s: spaces both sides (1), NULL (2), '' (3), a tab and a newline (4),
--      U+00A0 and U+3000 (5), U+001C and U+001F, which Python strips and
--      polars does not (6), separators inside, doubled, leading and trailing
--      (7 to 10), no separator (11), a two-character separator three times
--      (12) and overlapping itself (13), two-byte letters around a separator
--      (14), x and y around text (15), only spaces (16), two key=value pairs
--      (17), U+0085 (18);
--   a, b, c: a NULL in each column and in all three (4), empty strings (5),
--      two-byte letters (6).
CREATE MACRO py_ws() AS
    chr(9) || chr(10) || chr(11) || chr(12) || chr(13) || chr(28) || chr(29) || chr(30) || chr(31)
    || chr(32) || chr(133) || chr(160) || chr(5760) || chr(8192) || chr(8193) || chr(8194) || chr(8195)
    || chr(8196) || chr(8197) || chr(8198) || chr(8199) || chr(8200) || chr(8201) || chr(8202)
    || chr(8232) || chr(8233) || chr(8239) || chr(8287) || chr(12288);

CREATE MACRO uni_ws() AS
    chr(9) || chr(10) || chr(11) || chr(12) || chr(13)
    || chr(32) || chr(133) || chr(160) || chr(5760) || chr(8192) || chr(8193) || chr(8194) || chr(8195)
    || chr(8196) || chr(8197) || chr(8198) || chr(8199) || chr(8200) || chr(8201) || chr(8202)
    || chr(8232) || chr(8233) || chr(8239) || chr(8287) || chr(12288);

CREATE TABLE t AS
SELECT id::BIGINT AS id, s::VARCHAR AS s, a::VARCHAR AS a, b::VARCHAR AS b, c::VARCHAR AS c
FROM (VALUES
    (1, '  pad  ', 'Ana', 'Q', 'Diaz'),
    (2, NULL, 'Bo', NULL, 'Lee'),
    (3, '', NULL, 'R', 'Ito'),
    (4, chr(9) || ' tab ' || chr(10), NULL, NULL, NULL),
    (5, chr(160) || 'nbsp' || chr(12288), '', '', 'x'),
    (6, chr(28) || 'ctl' || chr(31), 'é', 'ü', ''),
    (7, 'a,b,c', 'x', 'y', 'z'),
    (8, 'a,,b', 'x', NULL, NULL),
    (9, ',lead', NULL, NULL, 'z'),
    (10, 'trail,', 'p', 'q', 'r'),
    (11, 'no sep', 'p', '', NULL),
    (12, 'x--y--z--w', 'm', 'n', 'o'),
    (13, 'a---b', 'm', 'n', 'o'),
    (14, 'é,ü', 'é', 'é', 'é'),
    (15, 'xyhixx', 'k', 'l', 'm'),
    (16, '   ', 'k', 'l', 'm'),
    (17, 'k=v; k2=v2', 'k', 'l', 'm'),
    (18, chr(133) || 'nel', 'k', 'l', 'm')
) AS v(id, s, a, b, c);

COPY t TO 'strings.parquet' (FORMAT parquet);
