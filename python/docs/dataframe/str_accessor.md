# The `.str` accessor

> **Newer than 0.1.1623.** komira 0.1.1623 and older releases do not have what this page describes. [The changelog](../../CHANGELOG.md) lists what each release added.

`s.str`, on a string column: `lower`, `upper`, `len`, `startswith`,
`endswith`, `contains` (a regular expression unless `regex=False`, and
`case=False`), `match`, `fullmatch`, `replace` (every occurrence, literal
unless `regex=True`), `slice(start, stop)` with bounds of 0 or more, `pad`
(never cuts a longer string) and `extract(pat, expand=False)` of one group (a
string that does not match gives `''`, where pandas gives NaN).

Joining and trimming strings:

- `a + b`, `a + "-"` and `"-" + a`, of string Series of one frame and str
  values: missing where either side is, as in pandas.
- `a.str.cat(others, sep=None, na_rep=None)`, with `others` a Series or a
  list of Series of the same frame: missing where any part is, unless
  `na_rep` stands in for a missing part. `cat()` with no `others`, which
  joins the whole column into one str, is refused by name.
- `strip`, `lstrip` and `rstrip`: with no argument they remove Python's
  whitespace (what `str.isspace()` holds for: tabs, line breaks, the
  no-break space and the other Unicode spaces), as pandas does; with a str
  they remove those characters.

A frame of pieces:

- `split(pat, n=n, expand=True)` cuts at the first `n` occurrences of the
  text `pat`: a frame of the columns `"0"` to `"n"`, the last one holding the
  rest, missing where a string has fewer pieces. `n` is needed: pandas makes
  as many columns as the longest string has pieces, and a frame's columns are
  fixed before it runs. `split(pat)` without `expand` is a list per row.
  `pat=None` (runs of whitespace) and a regular expression are refused by
  name.
- `get(i)` of the lists `split(pat)` gives: item `i` of each list, counted
  from 0, or from the end when `i` is negative; missing past either end. On
  a Series of lists `get` is the one `.str` method; on a string Series it is
  refused by name (pandas gives the `i`-th character there).
- `partition(sep)`: the frame of the text before the first `sep`, `sep` and
  the text after it, or the string and two empty strings when it has none.
- `extract(pat)` (`expand=True`): a frame with a column per capture group,
  named by the group's name or its number from `"0"`, up to nine groups.

`df[["first", "rest"]] = s.str.split(",", n=1, expand=True)` sets the columns
of a frame of pieces in order, as pandas does.

A regular expression over a computed Series (`s.str.lower().str.contains(p)`)
is refused at `materialize()` today: assign the computed column first. The
verbs above that run one, `strip`, `split`, `partition` and `extract`, take a
column, so strip first in a chain (`s.str.strip().str.lower()`). `rsplit`,
`rpartition` and the others pandas has are refused by name.

Back to [the DataFrame overview](overview.md).
