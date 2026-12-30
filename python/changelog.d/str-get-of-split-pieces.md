- **`s.str.get(i)` on the pandas-shaped Series.** `s.str.get(i)` takes item `i` of each list `s.str.split(sep)`
  gives (counted from 0, or from the end when `i` is negative; a missing value past either end), as pandas
  does. `get` on a Series of strings, where pandas gives the `i`-th character, is refused by name. It builds a
  list-subscript plan node and runs with no SQL.
