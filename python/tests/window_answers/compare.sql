-- answer_difference(got, want): NULL when the two texts are equal byte for
-- byte, else the number of the first line (text between LF bytes) where they
-- differ; a text that ends sooner differs at the line past its end, so a
-- missing trailing LF is a difference too. compare_check.sql holds it to
-- known pairs.
CREATE MACRO answer_lines(t) AS string_split(coalesce(t, ''), chr(10));
CREATE MACRO answer_difference(got, want) AS CASE
    WHEN got IS NOT DISTINCT FROM want THEN NULL
    ELSE list_filter(
        generate_series(1, greatest(len(answer_lines(got)), len(answer_lines(want)))),
        lambda i: answer_lines(got)[i] IS DISTINCT FROM answer_lines(want)[i])[1]
    END;
