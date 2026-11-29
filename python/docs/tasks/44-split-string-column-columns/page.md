# How do I split a string column into several columns?

In SQL, take each part with `split_part(s, sep, n)`, or index the list `string_split(s, sep)` with `[n]`; both count from 1. On the pandas-shaped frame, `.str.split(sep, n=..., expand=True)` returns a frame of `n + 1` columns.

<!-- include example.py -->
```python
from pathlib import Path

import komira

Path("people.csv").write_text("id,full_name\n1,Ana Smith\n2,Bo Lee\n3,Cy\n")

# SQL: split_part takes the n-th part (1-based) of the string split on the
# separator. A part the string lacks is ''.
with komira.Session() as s:
    s.register_csv("people", "people.csv")
    sql = (
        "SELECT id,"
        " split_part(full_name, ' ', 1) AS first,"
        " split_part(full_name, ' ', 2) AS last"
        " FROM people ORDER BY id"
    )
    for row in s.sql(sql).to_arrow().to_pylist():
        print(row)

# pandas-shaped: str.split with n= gives a frame of n + 1 columns, named "0",
# "1", ..., "n"; the last holds what follows the n-th separator. A name with no
# second part has a missing value there, not ''.
df = komira.read_csv("people.csv")
parts = df["full_name"].str.split(" ", n=1, expand=True)
parts = parts.rename(columns={"0": "first", "1": "last"})
print(parts.sort_values("first").materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
{'id': 1, 'first': 'Ana', 'last': 'Smith'}
{'id': 2, 'first': 'Bo', 'last': 'Lee'}
{'id': 3, 'first': 'Cy', 'last': ''}
[{'first': 'Ana', 'last': 'Smith'}, {'first': 'Bo', 'last': 'Lee'}, {'first': 'Cy', 'last': None}]
```

## Notes

- `.str.split(sep, n=1, expand=True)` returns a frame of the parts only, with columns named `"0"` and `"1"` (pandas names them 0 and 1). The last column holds the rest of the string after the `n`-th separator, as in pandas, so `"Ana van Dyk"` gives `Ana` and `van Dyk`. A string with fewer than `n` separators has a missing value in the columns it lacks, and the frame always has `n + 1` columns, where pandas has as many as the widest row has.
- `.str.split(expand=True)` without `n=` is refused, and the message says to pass `n=`: its columns would depend on the data, which waits for the design of results whose columns depend on the data (the same question as pivot). `probe_split_expand.py` beside this page tries `.str.split(" ", expand=True)` and must fail with the line in `probe_split_expand.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it (komira-ai/komira#2375).
- `.str.split(sep)` without `expand` gives a Series of lists, and `.str.get(i)` of that Series takes item `i` (counted from 0, or from the end when negative). `.str.split()` without a separator, which splits on whitespace, and `.str.split(sep, n=1)` without `expand=True` are refused by name.
- The frame holds the split columns only, and a komira frame has no index to line it up with the rows it came from, so a column of it cannot be assigned into the frame it was made from: take the other columns with their own `.str.extract(..., expand=False)` or SQL.
- The number of parts is fixed in the query: one `split_part` call per column, or `n` in `.str.split`. `split_part` gives `''` for a part the string lacks, not NULL; `string_split(s, sep)[n]` gives NULL there, and a negative `n` counts from the end in both.
- `.str.partition()` and `.str.rsplit()` are refused by name, and `substr(full_name, 1, strpos(full_name, ' ') - 1)` is refused because `substr` takes only an integer literal as its length.

## Related

- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40, works)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43, partial)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, partial)
- How do I flatten nested JSON into columns? (rank 45, gap; no page yet)
