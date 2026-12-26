-- The same aggregates per group of k, one row per group, the NULL group
-- first: groups of several values, a group of one value and a group of only
-- NULLs.
SELECT k, median(x) AS med, stddev_samp(x) AS sds, stddev_pop(x) AS sdp, var_samp(x) AS vs, var_pop(x) AS vp FROM stat_groups GROUP BY k ORDER BY k ASC NULLS FIRST
