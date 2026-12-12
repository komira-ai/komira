# Frame window answers

The answers the frame window tests are held to, written by the pinned DuckDB as a build action
that runs no komira code (`//python/tests:window_answers`, a `sql_oracle`):

- `tables.sql` writes the tables: `events.parquet` (events of users, with timestamps in
  microseconds and in milliseconds), `sales.parquet` (values to rank, with ties and NULLs) and an
  empty file of each.
- `cases.sql` runs each case over them, one `COPY` line per case, its comment naming the frame
  program it stands for, and writes `<case>.tsv`.
- `check.sql` holds every answer to the committed `expected/<case>.tsv` byte for byte, by
  `answer_difference` (`compare.sql`); `//python/tests:window_answers_compare_check` holds that
  comparison to known pairs (`compare_check.sql`).

`test_frame_window_answers.py` (pandas-shaped frame) and `test_pl_window_answers.py` (komira.pl)
read the tables the action wrote and the committed answers, run the frame programs and compare.

## Adding a case

Add its `COPY` line to `cases.sql` in name order, its name to `_WINDOW_ANSWER_CASES` in
`python/tests/BUCK`, an empty `expected/<case>.tsv`, and the program to a test. Then write the
answers without the check and copy the case's answer over the empty file:

```
./buck2 build '//python/tests:window_answers[<case>.tsv]' -c komira_window_answers.write=true --show-full-output
```

Regenerate `check.sql` in the same order as the cases (one `INSERT` line per case).
