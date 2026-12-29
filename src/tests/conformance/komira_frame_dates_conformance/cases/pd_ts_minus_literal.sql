-- pandas ta - Timestamp literal, total_seconds().
SELECT k,
    (epoch_us(ta) - epoch_us(TIMESTAMP '2026-09-01 00:00:00')) / 1000000 AS total_seconds
FROM dates ORDER BY k;
