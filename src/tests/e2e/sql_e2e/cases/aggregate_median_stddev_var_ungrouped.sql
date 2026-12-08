-- median and the sample and population standard deviation and variance of an
-- INTEGER column holding NULLs, no group. stat_groups' variance is exact
-- in doubles on any split of its rows, so the answer is DuckDB's bits.
SELECT median(x) AS med, stddev(x) AS sd, stddev_samp(x) AS sds, stddev_pop(x) AS sdp, variance(x) AS vr, var_samp(x) AS vs, var_pop(x) AS vp FROM stat_groups ORDER BY med ASC NULLS LAST
