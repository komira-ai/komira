-- pandas (tb - ta): whole days (floor, exact in integers) and total_seconds().
SELECT k,
    CAST(floor((epoch_us(tb) - epoch_us(ta))::HUGEINT / 86400000000::HUGEINT) AS BIGINT) AS days,
    (epoch_us(tb) - epoch_us(ta)) / 1000000 AS total_seconds
FROM dates ORDER BY k;
