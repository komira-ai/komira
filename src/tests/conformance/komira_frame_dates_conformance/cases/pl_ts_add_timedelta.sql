-- polars timestamp column plus and minus a timedelta.
SELECT k, ta + INTERVAL '1 day 1 microsecond' AS plus, ta - INTERVAL 30 MINUTE AS minus
FROM dates ORDER BY k;
