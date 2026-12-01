# How do I melt (unpivot) wide data to long?

In SQL, `UNPIVOT (score FOR quarter IN (q1, q2, q3))` turns the listed columns into a name column and a value column; on the pandas-shaped frame call `df.melt(id_vars=..., var_name=..., value_name=...)`, and on `komira.pl` `lf.unpivot(on, index=..., variable_name=..., value_name=...)`.

<!-- include example.py -->
```python
from pathlib import Path

import komira
from komira import pl

Path("scores.csv").write_text(
    "name,q1,q2,q3\n"
    "Ana,10,20,30\n"
    "Bo,5,,7\n"
    "Cy,1,2,3\n"
)

# SQL UNPIVOT: one row per name and quarter; a NULL score is left out.
with komira.Session() as s:
    s.register_csv("scores", "scores.csv")
    long = s.sql(
        "SELECT * FROM scores UNPIVOT (score FOR quarter IN (q1, q2, q3))"
        " ORDER BY name, quarter"
    )
    print(long.to_arrow().to_pylist())

    # The same rows by hand: one SELECT per column, stacked with UNION ALL,
    # which keeps the NULL score.
    long = s.sql(
        "SELECT name, 'q1' AS quarter, q1 AS score FROM scores"
        " UNION ALL SELECT name, 'q2', q2 FROM scores"
        " UNION ALL SELECT name, 'q3', q3 FROM scores"
        " ORDER BY name, quarter"
    )
    print(long.to_arrow().to_pylist())

# pandas-shaped: melt, every column not in id_vars becoming rows.
df = komira.read_csv("scores.csv")
long = df.melt(id_vars=["name"], var_name="quarter", value_name="score")
print(long.sort_values(["name", "quarter"]).materialize().to_arrow().to_pylist())

# polars-shaped: unpivot, the same with polars' names.
lf = pl.scan_csv("scores.csv")
long = lf.unpivot(["q1", "q2", "q3"], index="name", variable_name="quarter", value_name="score")
print(long.sort("name", "quarter").collect().to_arrow().to_pylist())

# Without the missing scores: drop the rows whose score is missing.
print(long.drop_nulls("score").sort("name", "quarter").collect().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'name': 'Ana', 'quarter': 'q1', 'score': 10}, {'name': 'Ana', 'quarter': 'q2', 'score': 20}, {'name': 'Ana', 'quarter': 'q3', 'score': 30}, {'name': 'Bo', 'quarter': 'q1', 'score': 5}, {'name': 'Bo', 'quarter': 'q3', 'score': 7}, {'name': 'Cy', 'quarter': 'q1', 'score': 1}, {'name': 'Cy', 'quarter': 'q2', 'score': 2}, {'name': 'Cy', 'quarter': 'q3', 'score': 3}]
[{'name': 'Ana', 'quarter': 'q1', 'score': 10}, {'name': 'Ana', 'quarter': 'q2', 'score': 20}, {'name': 'Ana', 'quarter': 'q3', 'score': 30}, {'name': 'Bo', 'quarter': 'q1', 'score': 5}, {'name': 'Bo', 'quarter': 'q2', 'score': None}, {'name': 'Bo', 'quarter': 'q3', 'score': 7}, {'name': 'Cy', 'quarter': 'q1', 'score': 1}, {'name': 'Cy', 'quarter': 'q2', 'score': 2}, {'name': 'Cy', 'quarter': 'q3', 'score': 3}]
[{'name': 'Ana', 'quarter': 'q1', 'score': 10}, {'name': 'Ana', 'quarter': 'q2', 'score': 20}, {'name': 'Ana', 'quarter': 'q3', 'score': 30}, {'name': 'Bo', 'quarter': 'q1', 'score': 5}, {'name': 'Bo', 'quarter': 'q2', 'score': None}, {'name': 'Bo', 'quarter': 'q3', 'score': 7}, {'name': 'Cy', 'quarter': 'q1', 'score': 1}, {'name': 'Cy', 'quarter': 'q2', 'score': 2}, {'name': 'Cy', 'quarter': 'q3', 'score': 3}]
[{'name': 'Ana', 'quarter': 'q1', 'score': 10}, {'name': 'Ana', 'quarter': 'q2', 'score': 20}, {'name': 'Ana', 'quarter': 'q3', 'score': 30}, {'name': 'Bo', 'quarter': 'q1', 'score': 5}, {'name': 'Bo', 'quarter': 'q2', 'score': None}, {'name': 'Bo', 'quarter': 'q3', 'score': 7}, {'name': 'Cy', 'quarter': 'q1', 'score': 1}, {'name': 'Cy', 'quarter': 'q2', 'score': 2}, {'name': 'Cy', 'quarter': 'q3', 'score': 3}]
[{'name': 'Ana', 'quarter': 'q1', 'score': 10}, {'name': 'Ana', 'quarter': 'q2', 'score': 20}, {'name': 'Ana', 'quarter': 'q3', 'score': 30}, {'name': 'Bo', 'quarter': 'q1', 'score': 5}, {'name': 'Bo', 'quarter': 'q3', 'score': 7}, {'name': 'Cy', 'quarter': 'q1', 'score': 1}, {'name': 'Cy', 'quarter': 'q2', 'score': 2}, {'name': 'Cy', 'quarter': 'q3', 'score': 3}]
```

## Notes

- `UNPIVOT` keeps every column it does not list (`name`), then adds the name column (`quarter`, holding `'q1'`, `'q2'`, `'q3'`) and the value column (`score`). `q1 AS 'first'` writes `first` in place of the column name.
- `melt` turns every column not in `id_vars` into rows when `value_vars` is left out; `unpivot` does the same for every column not in `index` when `on` is None. The new columns are named `variable` and `value` unless `var_name` and `value_name` (`variable_name` and `value_name` in `komira.pl`) say otherwise. `komira.melt(df, ...)` is the same as `df.melt(...)`.
- The melted columns must be of one type: pandas would make an object column of an int and a float, and polars and DuckDB would cast some pairs to a common type, while komira refuses them by name; cast them first with `astype`, `cast` or SQL `CAST`.
- `UNPIVOT` leaves out a NULL value (`Bo` has no `q2` row), as DuckDB does; `UNPIVOT INCLUDE NULLS (...)` keeps it. `melt`, `unpivot` and the `UNION ALL` form keep it as a row with a missing score, as pandas and polars do; drop those rows with `dropna(subset=["score"])` or `drop_nulls("score")`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, `sort_values` or `sort`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, partial)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, partial)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, partial)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
