-- DuckDB's answer to each case of test_frame_strings, run after data.sql:
-- the SQL that means what the pandas or polars program means, one COPY per
-- case to `<case>.parquet`. The programs are in test_frame_strings.py under
-- the same names.

-- pandas: s + t is NULL where either is (DuckDB's ||).
COPY (SELECT id, a || b AS r FROM t ORDER BY id) TO 'plus.parquet' (FORMAT parquet);
COPY (SELECT id, a || '-' || b AS r FROM t ORDER BY id) TO 'plus_literal.parquet' (FORMAT parquet);
COPY (SELECT id, '>' || a AS r FROM t ORDER BY id) TO 'literal_plus.parquet' (FORMAT parquet);

-- pandas: str.cat with others is NULL where any operand is, unless na_rep
-- stands in for it.
COPY (SELECT id, a || '-' || b || '-' || c AS r FROM t ORDER BY id) TO 'cat_sep.parquet' (FORMAT parquet);
COPY (SELECT id, a || c AS r FROM t ORDER BY id) TO 'cat_one.parquet' (FORMAT parquet);
COPY (
    SELECT id, coalesce(a, '?') || ' ' || coalesce(b, '?') || ' ' || coalesce(c, '?') AS r FROM t ORDER BY id
) TO 'cat_na_rep.parquet' (FORMAT parquet);

-- pandas: strip, lstrip and rstrip remove Python's whitespace by default, and
-- the characters of to_strip when it is given.
COPY (SELECT id, trim(s, py_ws()) AS r FROM t ORDER BY id) TO 'strip.parquet' (FORMAT parquet);
COPY (SELECT id, ltrim(s, py_ws()) AS r FROM t ORDER BY id) TO 'lstrip.parquet' (FORMAT parquet);
COPY (SELECT id, rtrim(s, py_ws()) AS r FROM t ORDER BY id) TO 'rstrip.parquet' (FORMAT parquet);
COPY (
    SELECT id, trim(s, 'xy,') AS r, ltrim(s, 'x') AS l, rtrim(s, ',') AS rr FROM t ORDER BY id
) TO 'strip_chars.parquet' (FORMAT parquet);

-- pandas: split(",", n=1, expand=True) gives the first piece and the rest; a
-- piece past the last separator is NULL.
COPY (
    SELECT
        id,
        CASE WHEN s IS NOT NULL THEN split_part(s, ',', 1) END AS first,
        CASE WHEN strpos(s, ',') > 0 THEN substr(s, strpos(s, ',') + 1) END AS rest
    FROM t ORDER BY id
) TO 'split_n1.parquet' (FORMAT parquet);
-- pandas: split("--", n=2, expand=True), columns "0", "1" and "2".
COPY (
    SELECT
        CASE WHEN s IS NOT NULL THEN split_part(s, '--', 1) END AS "0",
        CASE WHEN len(string_split(s, '--')) >= 2 THEN split_part(s, '--', 2) END AS "1",
        CASE WHEN regexp_matches(s, '^(?s:.*?)--(?s:.*?)--') THEN regexp_extract(s, '^(?s)(?:.*?--){2}(.*)$', 1) END
            AS "2"
    FROM t ORDER BY id
) TO 'split_n2.parquet' (FORMAT parquet);
-- pandas: split(",") without expand, a list per row.
COPY (SELECT id, string_split(s, ',') AS r FROM t ORDER BY id) TO 'split_list.parquet' (FORMAT parquet);

-- pandas: partition(",") is the text before the first separator, the
-- separator and the text after it, or the string and two empty strings.
COPY (
    SELECT
        id,
        CASE WHEN strpos(s, ',') > 0 THEN substr(s, 1, strpos(s, ',') - 1) ELSE s END AS head,
        CASE WHEN s IS NULL THEN NULL WHEN strpos(s, ',') > 0 THEN ',' ELSE '' END AS sep,
        CASE WHEN s IS NULL THEN NULL WHEN strpos(s, ',') > 0 THEN substr(s, strpos(s, ',') + 1) ELSE '' END AS tail
    FROM t ORDER BY id
) TO 'partition.parquet' (FORMAT parquet);

-- pandas: extract with two groups, the first named, as a frame; a string that
-- does not match gives '' (DuckDB's regexp_extract, as komira's extract does).
COPY (
    SELECT regexp_extract(s, '(\w+)=(\w+)', 1) AS key, regexp_extract(s, '(\w+)=(\w+)', 2) AS "1"
    FROM t ORDER BY id
) TO 'extract_groups.parquet' (FORMAT parquet);

-- Every pandas verb over a frame with no rows.
COPY (
    SELECT id, a || b AS plus, trim(s, py_ws()) AS strip, split_part(s, ',', 1) AS first,
        CASE WHEN strpos(s, ',') > 0 THEN substr(s, strpos(s, ',') + 1) END AS rest
    FROM t WHERE id > 100 ORDER BY id
) TO 'empty.parquet' (FORMAT parquet);

-- The pieces of a frame sorted by id descending, in that order.
COPY (
    SELECT
        CASE WHEN s IS NOT NULL THEN split_part(s, ',', 1) END AS "0",
        CASE WHEN strpos(s, ',') > 0 THEN substr(s, strpos(s, ',') + 1) END AS "1"
    FROM t ORDER BY id DESC
) TO 'split_sorted.parquet' (FORMAT parquet);

-- polars: + of two strings and concat_str are NULL where an operand is;
-- concat_str(ignore_nulls=True) skips them (DuckDB's concat_ws).
COPY (SELECT id, a || b AS r FROM t ORDER BY id) TO 'pl_plus.parquet' (FORMAT parquet);
COPY (SELECT id, a || '-' || b || '-' || c AS r FROM t ORDER BY id) TO 'pl_concat_str.parquet' (FORMAT parquet);
COPY (SELECT id, concat_ws('-', a, b, c) AS r FROM t ORDER BY id) TO 'pl_concat_str_ignore_nulls.parquet' (FORMAT parquet);

-- polars: strip_chars and its two sides remove Unicode's White_Space by
-- default (not U+001C to U+001F), and the characters given when there are.
COPY (
    SELECT id, trim(s, uni_ws()) AS r, ltrim(s, uni_ws()) AS l, rtrim(s, uni_ws()) AS rr FROM t ORDER BY id
) TO 'pl_strip_chars.parquet' (FORMAT parquet);
COPY (
    SELECT id, trim(s, 'xy,') AS r, ltrim(s, 'x') AS l, rtrim(s, ',') AS rr FROM t ORDER BY id
) TO 'pl_strip_chars_given.parquet' (FORMAT parquet);

-- polars: split(by) is a list per row.
COPY (
    SELECT id, string_split(s, ',') AS r, string_split(s, '--') AS r2 FROM t ORDER BY id
) TO 'pl_split.parquet' (FORMAT parquet);

-- The polars verbs over a frame with no rows (a list column with no rows is
-- not in it: the engine's empty result has no list child yet).
COPY (
    SELECT id, a || b AS plus, trim(s, uni_ws()) AS strip
    FROM t WHERE id > 100 ORDER BY id
) TO 'pl_empty.parquet' (FORMAT parquet);
