- **Skip the lines above a CSV file's header.** `komira.read_csv(path, skiprows=n)` skips the
  first `n` lines of the file before the header, as pandas' integer `skiprows` and SQL's
  `read_csv(..., skip = n)` do. The skip is in raw lines, so a quote in a skipped line opens no
  field; `0` and `None` skip nothing. A negative count raises `ValueError`, a skip that leaves no
  line of the file raises `KomiraError` naming `CSV_SKIP_PAST_END`, and a list of row numbers or a
  function for `skiprows` raises `UnsupportedOperation`. A skip above `0` needs the library of this
  release (ABI 1.14); a skip of `0` still works with an older one.
