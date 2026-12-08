# How do I lowercase, trim and replace text in a column?

Use `lower`, `trim` and `replace` in SQL, or `.str.strip()`, `.str.lower()` and `.str.replace()` on the pandas-shaped frame.

<!-- include example.py -->
```python
from pathlib import Path

import komira

Path("people.csv").write_text(
    "id,name\n"
    '1,"  Ana SMITH "\n'
    "2,bo-JONES\n"
    '3," cy   LEE"\n'
)

# SQL: lower, trim and replace compose as functions.
with komira.Session() as s:
    s.register_csv("people", "people.csv")
    clean = s.sql(
        "SELECT id, replace(lower(trim(name)), '-', ' ') AS name"
        " FROM people ORDER BY id"
    )
    print(clean.to_arrow().to_pylist())

# pandas-shaped: .str.strip(), .str.lower() and .str.replace().
df = komira.read_csv("people.csv")
df["name"] = df["name"].str.strip().str.lower().str.replace("-", " ", regex=False)
print(df.sort_values("id").materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'name': 'ana smith'}, {'id': 2, 'name': 'bo jones'}, {'id': 3, 'name': 'cy   lee'}]
[{'id': 1, 'name': 'ana smith'}, {'id': 2, 'name': 'bo jones'}, {'id': 3, 'name': 'cy   lee'}]
```

## Notes

- SQL `trim` removes spaces only. `.str.strip()` removes all whitespace (tabs, newlines, the no-break space), as pandas does; `.str.lstrip()` and `.str.rstrip()` remove it at one end, and each takes the characters to remove instead (`.str.strip("-")`). Strip a column, not a computed value: `.str.strip()` comes first in a chain.
- `.str.replace()` replaces the text itself by default (`regex=False`), as pandas does; `regex=True` takes a regular expression. `n=` (first n occurrences) and a function as the replacement are refused.
- The polars-shaped frame has `str.to_lowercase()` and `str.strip_chars()` (with `str.strip_chars_start()` and `str.strip_chars_end()`), but no replace yet (komira-ai/komira#2371).
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
