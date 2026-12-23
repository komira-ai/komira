-- polars str.to_datetime: microseconds, and truncated to milliseconds.
SELECT k, strptime(us, '%m/%d/%Y') AS us, strptime(iso, ['%Y-%m-%d', '%Y-%m-%d %H:%M:%S', '%Y-%m-%dT%H:%M:%S', '%Y-%m-%d %H:%M:%S.%f', '%Y-%m-%dT%H:%M:%S.%f']) AS iso,
    CAST(date_trunc('millisecond', strptime(iso, ['%Y-%m-%d', '%Y-%m-%d %H:%M:%S', '%Y-%m-%dT%H:%M:%S', '%Y-%m-%d %H:%M:%S.%f', '%Y-%m-%dT%H:%M:%S.%f'])) AS TIMESTAMP_MS) AS iso_ms
FROM texts ORDER BY k;
