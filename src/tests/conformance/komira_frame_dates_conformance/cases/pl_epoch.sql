-- polars .dt.epoch(time_unit=): floor division in exact integers; a Date's epoch in days and seconds.
SELECT k,
    CAST(floor(epoch_us(ta)::HUGEINT / 1000000::HUGEINT) AS BIGINT) AS s,
    CAST(floor(epoch_us(ta)::HUGEINT / 1000::HUGEINT) AS BIGINT) AS ms,
    epoch_us(ta) AS us,
    epoch_us(ta) * 1000 AS ns,
    CAST(floor(epoch_us(ta)::HUGEINT / 86400000000::HUGEINT) AS BIGINT) AS d,
    a - DATE '1970-01-01' AS a_d,
    (a - DATE '1970-01-01') * 86400 AS a_s
FROM dates ORDER BY k;
