- **Text to numbers.** SQL `CAST` and `TRY_CAST` from text to `BIGINT`, `INTEGER`, `DOUBLE` and
  `REAL` give DuckDB's values, where they were refused before: `'2.5'` is 3 as an integer, `'1e3'`
  and `'0x1F'` are numbers, and `TRY_CAST` is NULL where the text is no number. `astype` reads text
  as pandas does (`'2.5'` as an integer fails, `' 12 '` and `'1_000'` are 12 and 1000) and
  `komira.pl` `cast` as polars does (`' 12 '` and `'2.5'` as an `int64` are null under
  `strict=False`); a `float32` from `astype` is rounded through a `float64`, as numpy rounds it.
