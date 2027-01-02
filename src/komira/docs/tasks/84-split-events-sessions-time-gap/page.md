# How do I split events into sessions by time gap?

Find the events that start a session, those with no event of the same user in the gap before them, by pairing events with `join_where` and keeping the unpaired ones with an anti join; an event's session number is then the count of its user's starts at or before it.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- The times are text in the CSV file; `col("ts").str.to_datetime().dt.epoch("s")` makes each a count of seconds, so the gap of 30 minutes is `- 1800`.
- A gap of exactly 30 minutes stays in the session (user 2's 12:00 and 12:30); one second more starts a new one (13:00:01).
- polars does this with `shift().over("user_id")` and `cum_sum().over("user_id")`, which the package does not have yet (komira-ai/komira#3106, komira-ai/komira#3092). The joins say the same without row order: `join_where` compares every event with every other of its user, so it suits a modest number of events per user.
- The example writes the session starts to `starts.parquet` with `sink_parquet` and scans that file in the next frame. The same frame in one piece, three joins over one scan, is refused with `PLAN_WIRE_TOO_DEEP` when it is collected (komira-ai/komira#3117).
- The second table counts the events of each session with a `group_by` of the numbered events.

## Related

- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77, partial)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
- [How do I convert a Unix timestamp to a datetime and back?](../82-convert-unix-timestamp-datetime-back/page.md) (rank 82)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
