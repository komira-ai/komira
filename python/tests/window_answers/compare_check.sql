-- answer_difference (compare.sql) over known pairs: equal texts are no
-- difference; a changed cell, an extra row, a missing row and a missing
-- trailing LF each report the line where the texts part. A pair whose report
-- is not the one listed fails the action, and its report is written to
-- compare_check.tsv.
CREATE TABLE pairs (got VARCHAR, want VARCHAR, line BIGINT);
INSERT INTO pairs VALUES
    ('id' || chr(10) || '1' || chr(10), 'id' || chr(10) || '1' || chr(10), NULL),
    ('id' || chr(10) || '1' || chr(10), 'id' || chr(10) || '2' || chr(10), 2),
    ('id' || chr(10) || '1' || chr(10) || '2' || chr(10), 'id' || chr(10) || '1' || chr(10), 3),
    ('id' || chr(10), 'id' || chr(10) || '1' || chr(10), 2),
    ('id' || chr(10) || '1', 'id' || chr(10) || '1' || chr(10), 3),
    ('', 'id' || chr(10), 1);
COPY (SELECT got, want, line, answer_difference(got, want) AS reported FROM pairs) TO 'compare_check.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
SELECT error('answer_difference(' || got || ', ' || want || ') reported ' || coalesce(CAST(reported AS VARCHAR), 'no difference') || ', not ' || coalesce(CAST(line AS VARCHAR), 'no difference'))
FROM (SELECT *, answer_difference(got, want) AS reported FROM pairs) WHERE reported IS DISTINCT FROM line;
