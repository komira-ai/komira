-- pandas to_datetime(unit=) over integer counts read in each unit.
SELECT k, make_timestamp(s * 1000000) AS from_s, make_timestamp_ms(ms) AS from_ms,
    make_timestamp(ms) AS from_us, make_timestamp_ns(ms) AS from_ns
FROM dates ORDER BY k;
