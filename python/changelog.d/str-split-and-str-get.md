- **`s.str.split(sep, n=, expand=)` and `s.str.get(i)` on the pandas-shaped Series.** `s.str.split(sep)`
  gives a Series of lists of strings, and `s.str.get(i)` takes item `i` of each list (counted from 0, or
  from the end when `i` is negative; a missing value past either end). `s.str.split(sep, n=1, expand=True)`
  gives a frame of `n + 1` columns named `"0"` to `"n"`, the last holding the rest of the string after the
  `n`-th separator, as pandas does, with a missing value in the columns a string has too few separators
  for. `regex` is read as pandas reads it (text for a one-character separator, a regular expression for a
  longer one). Refused by name, with what to write instead: no `sep`, a compiled pattern, `expand=True`
  without `n=`, a limit `n` without `expand=True`, a regular expression with a capture group, one that
  can match the empty string, one with the verbose flag, and one the engine reads differently from Python's
  `re` (a `$`, a `\x`, `\u`, `\U`, `\N` or digit escape, a POSIX class, `{,m}`), and `get` on a Series of strings. Each builds plan nodes and runs with no SQL.
