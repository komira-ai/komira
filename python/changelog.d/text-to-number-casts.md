- **Text to numbers.** `astype` reads text as pandas does (`'2.5'` as an integer fails, `' 12 '`
  and `'1_000'` are 12 and 1000) and `komira.pl` `cast` as polars does (`' 12 '` and `'2.5'` as an
  `int64` are null under `strict=False`); a `float32` from `astype` is rounded through a `float64`,
  as numpy rounds it.
