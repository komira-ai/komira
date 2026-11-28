# How do I concatenate string columns?

In SQL, `concat(a, ' ', b)` joins columns, `concat_ws(' ', a, b, c)` joins them with a separator and skips a missing one, and `a || b` joins them and gives NULL if either is NULL; on the pandas-shaped frame, `+` and `Series.str.cat` do the same as pandas.

<!-- include example.py -->
```python
from pathlib import Path

import komira

Path("people.csv").write_text(
    "id,first,middle,last\n"
    "1,Ana,Q,Diaz\n"
    "2,Bo,,Lee\n"
    "3,Cy,R,Ito\n"
)

with komira.Session() as s:
    s.register_csv("people", "people.csv")

    # concat joins the values as they are.
    full = s.sql("SELECT id, concat(first, ' ', last) AS name FROM people ORDER BY id")
    print(full.to_arrow().to_pylist())

    # concat_ws puts a separator between the values and skips a missing one.
    spaced = s.sql(
        "SELECT id, concat_ws(' ', first, middle, last) AS name FROM people ORDER BY id"
    )
    print(spaced.to_arrow().to_pylist())

    # || gives NULL if either side is NULL (as in DuckDB), unlike concat.
    piped = s.sql("SELECT id, first || ' ' || last AS name FROM people ORDER BY id")
    print(piped.to_arrow().to_pylist())

    # The empty middle on row 2 is NULL, so that whole row is None here.
    piped_mid = s.sql(
        "SELECT id, first || ' ' || middle || ' ' || last AS name FROM people ORDER BY id"
    )
    print(piped_mid.to_arrow().to_pylist())

# pandas-shaped: + joins string columns, and a missing value gives a missing result.
df = komira.read_csv("people.csv")
df["name"] = df["first"] + " " + df["last"]
df["with_middle"] = df["first"].str.cat(df["middle"], sep=" ")
print(df.sort_values("id").materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'name': 'Ana Diaz'}, {'id': 2, 'name': 'Bo Lee'}, {'id': 3, 'name': 'Cy Ito'}]
[{'id': 1, 'name': 'Ana Q Diaz'}, {'id': 2, 'name': 'Bo Lee'}, {'id': 3, 'name': 'Cy R Ito'}]
[{'id': 1, 'name': 'Ana Diaz'}, {'id': 2, 'name': 'Bo Lee'}, {'id': 3, 'name': 'Cy Ito'}]
[{'id': 1, 'name': 'Ana Q Diaz'}, {'id': 2, 'name': None}, {'id': 3, 'name': 'Cy R Ito'}]
[{'id': 1, 'first': 'Ana', 'middle': 'Q', 'last': 'Diaz', 'name': 'Ana Diaz', 'with_middle': 'Ana Q'}, {'id': 2, 'first': 'Bo', 'middle': None, 'last': 'Lee', 'name': 'Bo Lee', 'with_middle': None}, {'id': 3, 'first': 'Cy', 'middle': 'R', 'last': 'Ito', 'name': 'Cy Ito', 'with_middle': 'Cy R'}]
```

## Notes

- `concat` and `concat_ws` both skip a NULL value, as in DuckDB: `concat('Cy', NULL)` is `'Cy'`. `concat_ws` also leaves out the separator for it, which is why the second row above has no double space.
- `||` gives NULL if either side is NULL, as in DuckDB, which differs from `concat` and `concat_ws`: they skip a NULL. A chain such as `first || ' ' || middle || ' ' || last` is NULL when any one value is NULL. The CSV reader reads an empty field as NULL, which is why `concat_ws` leaves out row 2's middle (`'Bo Lee'`, one space) and `||` gives `None` for that row.
- `+` on string Series and `str.cat(others, sep=...)` give a missing value where either side is missing, as pandas does, so `df["first"].str.cat(df["middle"], sep=" ")` is `None` on row 2. `str.cat`'s `na_rep` fills a missing value with the given text instead.
- `str.cat()` with no `others` would reduce a whole column to one string, and is refused by name.
- `+` of a string and a number is refused (`TypeError`), as in pandas. A non-string operand of `||` is refused at bind; cast it to text first.
- `concat` takes string columns only: `concat(1, first)` is refused, so cast a number to text first.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
