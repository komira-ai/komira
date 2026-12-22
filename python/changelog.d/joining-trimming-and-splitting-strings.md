- **Joining, trimming and splitting strings on the frames.** On the pandas-shaped frame, `+` of two
  string Series (or of a Series and a str) joins them, missing where either is, and
  `s.str.cat(others, sep=..., na_rep=...)` joins a Series with others of the same frame. `s.str.strip()`,
  `s.str.lstrip()` and `s.str.rstrip()` remove Python's whitespace or the characters given.
  `s.str.split(pat, n=n, expand=True)` gives a frame of the first `n` pieces and the rest,
  `s.str.split(pat)` a list per row, `s.str.partition(sep)` the frame of the text before the first
  `sep`, `sep` and the rest, and `s.str.extract(pat)` a frame with a column per capture group;
  `df[["a", "b"]] = ...` sets the columns of such a frame. On `komira.pl`, `+` of two strings and
  `komira.pl.concat_str(exprs, separator=..., ignore_nulls=...)` join strings,
  `.str.strip_chars()`, `.str.strip_chars_start()` and `.str.strip_chars_end()` remove whitespace or
  the characters given, and `.str.split(by)` gives a list per row. Before, each was refused by name,
  and `+` of two string Series failed when the frame ran.
