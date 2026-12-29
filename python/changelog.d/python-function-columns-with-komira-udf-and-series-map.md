- **Python function columns with `komira.udf` and `Series.map`.** `@komira.udf` declares a
  function defined at the top level of a `.py` module, and `df.assign(y=df["x"].map(f))` adds
  the column of `f` over `x`: the frame's plan carries the function, and the engine calls it in
  worker processes when the frame runs, on the Linux wheels (the macOS wheel does not carry the
  worker runtime yet). `f` may also be a plain function of a module, called with every value
  (`na_action=None`) or given a null for a null (`na_action="ignore"`). A function that raises
  fails the run with `UDF_RAISED` and its row in the batch; a worker that dies fails it with
  `UDF_WORKER_CRASHED`, and the session runs the next frame in a new worker. A dict, a Series, a
  row or `map_batches_frame` function and a function of more than one argument are refused by
  `Series.map`, and a call inside a larger expression or a filter is refused by the engine with
  `LOWERING_UDF_UNSERVED`. A `row` function whose reads fall outside its `columns=` is refused
  when it is decorated, with `UDF_FIELD_NOT_DECLARED`. It needs a libkomira that has the UDF
  runtime entry (ABI 1.18).
