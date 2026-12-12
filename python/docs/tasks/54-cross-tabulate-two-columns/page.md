# How do I cross-tabulate two columns?

Count the rows per pair of values: `GROUP BY` both columns for the long form, or one `count(CASE WHEN ...)` per value of the second column for the table form; `komira.crosstab(df["team"], df["priority"])` does the table form on the pandas-shaped frame.

<!-- include example.py -->
```python
from pathlib import Path

import komira
from komira import pl

Path("tickets.csv").write_text(
    "team,priority\n"
    "web,high\n"
    "web,low\n"
    "web,high\n"
    "api,low\n"
    "api,low\n"
    "data,high\n"
)

# SQL: one count per value of the second column, one row per value of the first.
# A pair that never occurs counts 0.
with komira.Session() as s:
    s.register_csv("tickets", "tickets.csv")
    table = s.sql(
        "SELECT team,"
        " count(CASE WHEN priority = 'high' THEN 1 END) AS high,"
        " count(CASE WHEN priority = 'low' THEN 1 END) AS low"
        " FROM tickets GROUP BY team ORDER BY team"
    )
    sql_table = table.to_arrow().to_pylist()
    print(sql_table)

    # The long form: one row per pair that occurs.
    pairs = s.sql(
        "SELECT team, priority, count(*) AS n FROM tickets"
        " GROUP BY team, priority ORDER BY team, priority"
    )
    print(pairs.to_arrow().to_pylist())

# pandas-shaped: the long form, one row per pair.
df = komira.read_csv("tickets.csv")
pairs = df.groupby(["team", "priority"]).agg(n=("priority", "count"))
print(pairs.sort_values(["team", "priority"]).materialize().to_arrow().to_pylist())

# polars-shaped: the wide form with when/then/otherwise.
high = pl.when(pl.col("priority") == "high").then(1).otherwise(0)
low = pl.when(pl.col("priority") == "low").then(1).otherwise(0)
wide = (
    pl.scan_csv("tickets.csv")
    .group_by("team")
    .agg(high.sum().alias("high"), low.sum().alias("low"))
    .sort("team")
    .collect()
)
print(wide.to_arrow().to_pylist())

# pandas-shaped: crosstab counts the rows of each pair, 0 for a pair that never
# occurs, and finds the second column's values from the data.
counts = komira.crosstab(df["team"], df["priority"])
assert counts.materialize().to_arrow().to_pylist() == sql_table
```

Output:

<!-- include expected_output.txt -->
```text
[{'team': 'api', 'high': 0, 'low': 2}, {'team': 'data', 'high': 1, 'low': 0}, {'team': 'web', 'high': 2, 'low': 1}]
[{'team': 'api', 'priority': 'low', 'n': 2}, {'team': 'data', 'priority': 'high', 'n': 1}, {'team': 'web', 'priority': 'high', 'n': 2}, {'team': 'web', 'priority': 'low', 'n': 1}]
[{'team': 'api', 'priority': 'low', 'n': 2}, {'team': 'data', 'priority': 'high', 'n': 1}, {'team': 'web', 'priority': 'high', 'n': 2}, {'team': 'web', 'priority': 'low', 'n': 1}]
[{'team': 'api', 'high': 0, 'low': 2}, {'team': 'data', 'high': 1, 'low': 0}, {'team': 'web', 'high': 2, 'low': 1}]
```

## Notes

- The `CASE` form writes out the values of the second column in the query; komira does not discover them from the data. A pair that never occurs counts 0.
- `count(CASE WHEN ... THEN 1 END)` ignores the rows where the condition is false, because `CASE` without `ELSE` gives NULL and `count` skips NULL.
- The long form lists only the pairs that occur; the table form also shows the pairs that do not, as 0.
- `komira.crosstab(df["team"], df["priority"])` counts the rows of each pair: one row per team, one column per priority, 0 for a pair that never occurs. The priorities are found from the data by a small query at the call (at most 10,000 distinct values), and the frame it returns reads the file again when it runs. Both arguments must be columns of one frame. `values` with an `aggfunc` aggregates a column instead of counting; `margins`, `normalize`, `rownames` and `colnames` are refused by name.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- How do I count how many times each value appears? (rank 9, works; no page yet)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
