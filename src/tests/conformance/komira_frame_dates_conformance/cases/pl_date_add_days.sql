-- polars date column plus and minus 7 days.
SELECT k, a + 7 AS plus, a - 7 AS minus FROM dates ORDER BY k;
