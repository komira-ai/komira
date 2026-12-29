# How do I split a string column into several columns?

On the pandas-shaped frame, `.str.split(sep, n=..., expand=True)` gives a column per piece, and `.str.extract(...)` a column per capture group.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- With `.str.extract(pat, expand=False)` each part is one regular expression with one capture group, so the number of parts is fixed in the code. A string with fewer parts than the patterns name gives `''` for the missing ones, where pandas gives a missing value.
- `.str.extract(pat)` returns a frame with a column per group, named by the group's name or its number; `expand=False` returns the one group of a one-group pattern.
- `.str.split(" ", n=1, expand=True)` cuts at the first `n` separators: a frame of `n + 1` columns named `0` to `n`, and `df[["first", "last"]] = ...` sets them. A piece a string lacks is missing, as in pandas. `.str.partition(" ")` gives the part before the first separator, the separator and the rest, and `.str.split(" ")` without `expand` a list per row.
- `.str.split(expand=True)` needs `n`: pandas makes as many columns as the longest string has pieces, which is known only once the rows are read, and a frame's columns are fixed before it runs (komira-ai/komira#2375). `probe_split_expand.py` beside this page tries `.str.split(" ", expand=True)` with no `n` and must fail with the line in `probe_split_expand.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `.str.rsplit()` and `.str.rpartition()` are refused by name.

## Related

- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40, works)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43, partial)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, works)
- [How do I flatten nested JSON into columns?](../45-flatten-nested-json-columns/page.md) (rank 45, partial)
