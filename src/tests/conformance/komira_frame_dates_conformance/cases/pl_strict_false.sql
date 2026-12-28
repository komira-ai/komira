-- polars str.to_datetime(strict=False): NULL for a text that does not parse.
SELECT k, try_strptime(us, '%m/%d/%Y') AS us, try_strptime(iso, ['%Y-%m-%d', '%Y-%m-%d %H:%M:%S', '%Y-%m-%dT%H:%M:%S', '%Y-%m-%d %H:%M:%S.%f', '%Y-%m-%dT%H:%M:%S.%f']) AS iso
FROM bad ORDER BY k;
