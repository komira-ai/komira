-- pandas to_datetime(format='%m/%d/%Y') and the ISO grammar over texts that parse.
SELECT k, strptime(us, '%m/%d/%Y') AS us, strptime(iso, ['%Y-%m-%d', '%Y-%m-%d %H:%M:%S', '%Y-%m-%dT%H:%M:%S', '%Y-%m-%d %H:%M:%S.%f', '%Y-%m-%dT%H:%M:%S.%f']) AS iso
FROM texts ORDER BY k;
