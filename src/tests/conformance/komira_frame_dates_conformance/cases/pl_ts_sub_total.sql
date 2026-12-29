-- polars (tb - ta) total_days, total_seconds (both truncate toward zero) and fractional seconds.
SELECT k, (epoch_us(tb) - epoch_us(ta)) // 86400000000 AS total_days, (epoch_us(tb) - epoch_us(ta)) // 1000000 AS total_seconds,
    (epoch_us(tb) - epoch_us(ta)) / 1000000 AS total_seconds_fractional
FROM dates ORDER BY k;
