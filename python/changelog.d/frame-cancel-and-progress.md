- **Ctrl-C and progress for frames.** `DataFrame.materialize()` and the polars-shaped
  `LazyFrame.collect()` now run their plan under a run handle (`komira_plan_stream_run`, libkomira ABI
  1.12), as `Session.sql` runs a query: Ctrl-C while the plan runs cancels it and raises
  `KeyboardInterrupt`, and the new keyword `progress=callback` is called with `(done, total)` plan
  segments. The frame writes (`to_parquet`, `sink_csv`, ...) are cancelled by Ctrl-C too. On an older
  library a frame runs as before, and a `progress` raises `KomiraError`.
