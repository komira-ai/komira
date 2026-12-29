- **Replace text in a column, and trim a set of characters in SQL.** In `komira.pl`,
  `expr.str.replace(pattern, value)` replaces the first match and `expr.str.replace_all(pattern,
  value)` every match, with `literal=True` for the text itself and `$1`, `${1}`, `$0` and `$$` in the
  value as polars reads them. SQL has DuckDB's `trim(s, chars)`, `ltrim(s, chars)` and
  `rtrim(s, chars)`; `trim(s)` still removes spaces only.
