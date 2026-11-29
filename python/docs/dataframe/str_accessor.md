# The `.str` accessor

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

`s.str`, on a string column (or on a Series of lists of strings, where only
`get(i)` reads): `lower`, `upper`, `len`, `startswith`,
`endswith`, `contains` (a regular expression unless `regex=False`, and
`case=False`), `match`, `fullmatch`, `replace` (every occurrence, literal
unless `regex=True`), `slice(start, stop)` with bounds of 0 or more, `pad`
(never cuts a longer string) and `extract(pat, expand=False)` of one group (a
string that does not match gives `''`, where pandas gives NaN), `split(sep)`
(a Series of lists) and `split(sep, n=1, expand=True)` (a frame of `n + 1`
columns named `"0"` to `"n"`, the last holding the rest of the string after the
`n`-th separator), and `get(i)` of the Series of lists `split` returns.
`split` refuses, by name, no `sep`, a compiled pattern, `expand=True` without
`n=` (it waits for the design of results whose columns depend on the data, the
same question as pivot), and a limit without `expand=True`. A regular expression `sep` is read by the
engine's dialect: one with a capture group, one that can match the empty string,
the verbose flag, a `$`, a `\x`, `\u`, `\U`, `\N` or digit escape, a POSIX class
`[:name:]` or `{,m}` is refused by name, since the engine reads it differently
from Python's `re`.

A regular expression over a computed Series (`s.str.lower().str.contains(p)`)
is refused at `materialize()` today: assign the computed column first. `strip`
and the others pandas has are refused by name.

Back to [the DataFrame overview](overview.md).
