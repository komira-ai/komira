-- pandas to_datetime(format=...).dt.date over texts.
SELECT k, CAST(strptime(us, '%m/%d/%Y') AS DATE) AS date FROM texts ORDER BY k;
