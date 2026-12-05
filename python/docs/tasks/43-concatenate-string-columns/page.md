# How do I concatenate string columns?

On the pandas-shaped frame, `+` joins string columns and text row by row, and `Series.str.cat` joins a column with others and a separator; a missing value gives a missing result, as in pandas.

<!-- include example.py -->
```python
from pathlib import Path

import komira

# Bo has no middle initial: an empty field, which read_csv reads as missing.
Path("people.csv").write_text(
    "id,first,middle,last\n"
    "1,Ana,Q,Diaz\n"
    "2,Bo,,Lee\n"
    "3,Cy,R,Ito\n"
)

df = komira.read_csv("people.csv")

# + joins string columns and text row by row.
df["name"] = df["first"] + " " + df["last"]

# str.cat joins a column with others, sep between them. A missing value on
# any side gives a missing result, as in pandas.
df["full"] = df["first"].str.cat([df["middle"], df["last"]], sep=" ")

# na_rep stands in for a missing value.
df["full_or_dash"] = df["first"].str.cat([df["middle"], df["last"]], sep=" ", na_rep="-")

for row in df.sort_values("id").materialize().to_arrow().to_pylist():
    print(row)
```

Output:

<!-- include expected_output.txt -->
```text
{'id': 1, 'first': 'Ana', 'middle': 'Q', 'last': 'Diaz', 'name': 'Ana Diaz', 'full': 'Ana Q Diaz', 'full_or_dash': 'Ana Q Diaz'}
{'id': 2, 'first': 'Bo', 'middle': None, 'last': 'Lee', 'name': 'Bo Lee', 'full': None, 'full_or_dash': 'Bo - Lee'}
{'id': 3, 'first': 'Cy', 'middle': 'R', 'last': 'Ito', 'name': 'Cy Ito', 'full': 'Cy R Ito', 'full_or_dash': 'Cy R Ito'}
```

## Notes

- `+` on string Series and `str.cat(others, sep=...)` give a missing value where any side is missing, as pandas does. The CSV reader reads Bo's empty middle field as missing, so his `full` is `None`.
- `str.cat`'s `na_rep` puts the given text in place of a missing value, so Bo's `full_or_dash` is `'Bo - Lee'`.
- `others` is a Series of the same frame, or a list of them. `str.cat()` with no `others` would reduce a whole column to one string, and is refused by name.
- `+` of a string Series and a number raises `TypeError`, as in pandas. Convert the number to text first.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
