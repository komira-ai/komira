# How do I convert a Unix timestamp to a datetime and back?

In SQL, `make_timestamp(unix_s * 1000000)` (or `make_timestamp_ms(unix_ms)`) makes a TIMESTAMP, and `date_diff('second', origin, ts)` against a column holding `make_timestamp(0)` gives the Unix timestamp back.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `make_timestamp(n)` reads `n` as microseconds since the Unix epoch and `make_timestamp_ms(n)` reads milliseconds; both answer a TIMESTAMP, which Python receives as a `datetime.datetime`. The argument must be an integer: a DOUBLE is refused by name, so cast it to BIGINT first.
- A multiplication that does not fit in 64 bits raises an overflow error; it does not wrap.
- `date_diff(unit, a, b)` takes two TIMESTAMP columns (or literals), so the Unix epoch has to sit in a column: `make_timestamp(0)` is named in a subquery and read from the outer query. A call written directly as the argument is refused.
- `epoch(ts)`, `epoch_ms(ts)`, `to_timestamp(n)`, `date_part('epoch', ts)` and `CAST(ts AS BIGINT)` are not served in SQL yet (komira-ai/komira#2344); the frames do both directions.
- The pandas-shaped frame reads the counts with `komira.to_datetime(s, unit="s")` (or `"ms"`, `"us"`, `"ns"`), as pandas does: the result is a timestamp in that unit. The polars-shaped frame reads them with `kpl.from_epoch(column, time_unit="s")`, a Datetime in microseconds, and gives them back with `.dt.epoch("s")` (or `"ms"`, `"us"`, `"ns"`), which rounds down before 1970 as polars does.

## Related

- How do I filter rows by a date range? (rank 83, works)
- How do I split events into sessions by time gap? (rank 84, works)
- How do I group by month or week? (rank 80, works)
- How do I fill gaps in a time series so every date is present? (rank 81, gap; no page yet)
