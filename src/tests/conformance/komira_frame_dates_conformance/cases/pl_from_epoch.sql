-- polars from_epoch(time_unit=) over integer counts.
SELECT k, make_timestamp(s * 1000000) AS s, make_timestamp(ms * 1000) AS ms, make_timestamp(ms) AS us,
    make_timestamp_ns(ms) AS ns, DATE '1970-01-01' + CAST(d AS INTEGER) AS d
FROM dates ORDER BY k;
