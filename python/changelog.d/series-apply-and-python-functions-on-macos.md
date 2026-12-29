- **`Series.apply` runs a Python function on every value, and the macOS wheel runs them too.**
  `df.assign(y=df["x"].apply(f))` is pandas' `Series.apply` of a function: `f`, a `komira.udf`
  or a plain function of a `.py` module, is called on each value as `Series.map(f)` calls it: a
  plain function is given None for a missing value, where pandas gives NaN in a float column,
  and a `komira.udf` gives a null for a null without a call unless its `null_mode="manual"`;
  the column's type is `f`'s return type. `args=`, keyword arguments for `f`,
  `by_row=False`, a method name and a list or dict of functions are refused by name, and a value
  the column's type cannot hold fails the run with `UDF_RETURN_TYPE_MISMATCH`. The macOS arm64
  wheel now carries the komira/python worker runtime (`komira/_lib/libkomira_udf_python.dylib`),
  so `Series.map`, `Series.apply` and komira.pl's `map_elements` and `map_batches` run there as
  on Linux.
