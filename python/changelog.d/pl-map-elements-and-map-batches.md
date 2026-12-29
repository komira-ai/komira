- **komira.pl runs Python functions with `map_elements` and `map_batches`.**
  `pl.col("x").map_elements(f, return_dtype="float64")` is the column of the Python function `f`
  over each value, and `map_batches(f, return_dtype=..., is_elementwise=True)` the column of `f`
  over the values in batches of pyarrow arrays; the engine calls `f` in worker processes when the
  frame is collected, on the Linux wheels (the macOS wheel does not carry the worker runtime yet).
  `f` is a plain function or a `komira.udf` of a `.py` module. polars' `skip_nulls` works as in
  polars: `True` gives a null for a null without a call, `False` calls `f` with `None`.
  `return_dtype` is a dtype name or a `pyarrow.DataType`, else the return hint gives the type.
  Refused by name: a lambda, `strategy="threading"`, `pass_name=True`, `returns_scalar=True`,
  `agg_list=True`, `map_batches` without `is_elementwise=True` (polars would give `f` the whole
  column), and a call inside a larger expression or a filter (`LOWERING_UDF_UNSERVED`).
