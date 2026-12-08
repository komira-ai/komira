-- pandas date column plus and minus a Timedelta (a timestamp result).
SELECT k, a + INTERVAL 7 DAY AS plus, a - INTERVAL 7 DAY AS minus, a + INTERVAL 36 HOUR AS plus_36h
FROM dates ORDER BY k;
