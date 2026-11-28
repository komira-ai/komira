- **`+` of string Series and `Series.str.cat(others)`.** `s + t`, `s + " " + t` and `s.str.cat(t, sep=" ")`
  on the pandas-shaped `DataFrame` concatenate string columns row by row, and a NULL in any operand gives
  NULL, as DuckDB's `||` does; `na_rep` replaces a NULL first. A string Series plus a number raises
  `TypeError`, and `str.cat()` without `others` is refused by name.
