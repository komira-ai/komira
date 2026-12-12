-- answer.tsv (answer.sql) must equal expected.tsv, the committed answer, byte
-- for byte; else the action fails with the first line that differs.
CREATE TABLE answer_lines AS SELECT
    string_split((SELECT content FROM read_text('answer.tsv')), chr(10)) AS got,
    string_split((SELECT content FROM read_text('expected.tsv')), chr(10)) AS want;
SELECT error('frame dates case: answer.tsv differs from the committed expected.tsv at line '
    || d || ': got ' || coalesce('"' || got[d] || '"', 'no line')
    || ', want ' || coalesce('"' || want[d] || '"', 'no line'))
FROM (
    SELECT got, want,
        list_filter(generate_series(1, greatest(len(got), len(want))),
            lambda i: got[i] IS DISTINCT FROM want[i])[1] AS d
    FROM answer_lines)
WHERE d IS NOT NULL;
