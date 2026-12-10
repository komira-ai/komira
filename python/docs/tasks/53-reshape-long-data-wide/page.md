# How do I reshape long data to wide?

In SQL, `PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))` makes one column per listed value, grouped by the other columns; on the pandas-shaped frame, `df.pivot(index="name", columns="quarter", values="score")`, or a merge of one filtered frame per new column.

<!-- include example.py -->
```python
from pathlib import Path

import komira

Path("scores.csv").write_text(
    "name,quarter,score\n"
    "Ana,q1,10\n"
    "Ana,q2,20\n"
    "Ana,q3,30\n"
    "Bo,q1,5\n"
    "Bo,q3,7\n"
    "Cy,q1,1\n"
    "Cy,q2,2\n"
)

# SQL PIVOT: one column per listed quarter, one row per name. A name with
# no row for a quarter gets NULL.
with komira.Session() as s:
    s.register_csv("scores", "scores.csv")
    wide = s.sql(
        "SELECT * FROM scores PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))"
        " ORDER BY name"
    )
    sql_wide = wide.to_arrow().to_pylist()
    print(sql_wide)

    # The same table by hand: one aggregate over CASE WHEN per new column,
    # grouped by the row key.
    wide = s.sql(
        "SELECT name,"
        " max(CASE WHEN quarter = 'q1' THEN score END) AS q1,"
        " max(CASE WHEN quarter = 'q2' THEN score END) AS q2,"
        " max(CASE WHEN quarter = 'q3' THEN score END) AS q3"
        " FROM scores GROUP BY name ORDER BY name"
    )
    print(wide.to_arrow().to_pylist())

# pandas-shaped: one filtered frame per new column, merged on the row key.
df = komira.read_csv("scores.csv")
wide = df[["name"]].drop_duplicates()
for quarter in ["q1", "q2", "q3"]:
    part = df[df["quarter"] == quarter][["name", "score"]].rename(columns={"score": quarter})
    wide = wide.merge(part, on="name", how="left")
print(wide.sort_values("name").materialize().to_arrow().to_pylist())

# pandas-shaped: pivot(index, columns, values) is the same table, found from
# the data: one small query at the call lists the quarters, and a name with two
# rows for one quarter is a ValueError there.
wide = df.pivot(index="name", columns="quarter", values="score")
assert wide.materialize().to_arrow().to_pylist() == sql_wide
```

Output:

<!-- include expected_output.txt -->
```text
[{'name': 'Ana', 'q1': 10, 'q2': 20, 'q3': 30}, {'name': 'Bo', 'q1': 5, 'q2': None, 'q3': 7}, {'name': 'Cy', 'q1': 1, 'q2': 2, 'q3': None}]
[{'name': 'Ana', 'q1': 10, 'q2': 20, 'q3': 30}, {'name': 'Bo', 'q1': 5, 'q2': None, 'q3': 7}, {'name': 'Cy', 'q1': 1, 'q2': 2, 'q3': None}]
[{'name': 'Ana', 'q1': 10, 'q2': 20, 'q3': 30}, {'name': 'Bo', 'q1': 5, 'q2': None, 'q3': 7}, {'name': 'Cy', 'q1': 1, 'q2': 2, 'q3': None}]
```

## Notes

- `PIVOT` groups by every column it does not name (`name`; `quarter` is the FOR column and `score` is inside the aggregate) and names each new column by its value. A name with no row for a quarter gets NULL (`Bo` has no `q2`, `Cy` has no `q3`). With more than one row per name and quarter, use `sum` or another aggregate in place of `max`.
- The new column names are the values listed after `IN`; komira does not read them from the data, so the statement form `PIVOT scores ON quarter USING max(score)` is refused. The value pivoted must be a BIGINT or a DOUBLE: over a text value, `max` is refused by name.
- `max(CASE WHEN quarter = 'q1' THEN score END)` per column is the same table by hand. An aggregate's `FILTER (WHERE ...)` clause is refused today, so `CASE WHEN` is the form to use there.
- `df.pivot(index="name", columns="quarter", values="score")` reads the quarters from the data: it runs two small queries at the call, one for the distinct quarters and one that checks no name has two rows for a quarter (`ValueError: Index contains duplicate entries, cannot reshape`, as in pandas). The frame it returns reads the file again when it runs. A missing quarter value, or `index` and `values` given as lists, is refused by name; for several rows per cell use `pivot_table` with an `aggfunc`. A missing quarter is a null.
- The same table by hand is a left `merge` of each quarter's rows onto the distinct row keys.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52, works)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
