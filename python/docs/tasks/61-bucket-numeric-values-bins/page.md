# How do I bucket numeric values into bins?

Label each range with `CASE WHEN` (or `when(...).then(...).otherwise(...)` on a polars-shaped frame), or subtract the remainder to get bins of equal width; on the pandas-shaped frame, `komira.cut` labels the ranges of a list of edges and `%` and `//` give the width.

<!-- include example.py -->
```python
from pathlib import Path

import komira
import komira.pl as pl

Path("scores.csv").write_text(
    "id,score\n"
    "1,95\n"
    "2,72\n"
    "3,58\n"
    "4,88\n"
    "5,41\n"
    "6,79\n"
    "7,100\n"
)

with komira.Session() as s:
    s.register_csv("scores", "scores.csv")

    # SQL: CASE WHEN gives each range a label.
    grades = s.sql(
        "SELECT id, CASE WHEN score >= 90 THEN 'A' WHEN score >= 70 THEN 'B' ELSE 'C' END AS grade"
        " FROM scores ORDER BY id"
    )
    sql_grades = grades.to_arrow().to_pylist()
    print(sql_grades)

    # SQL: bins of equal width, here 20: score minus its remainder is the bin's start.
    widths = s.sql(
        "SELECT lo, count(*) AS n FROM (SELECT score - score % 20 AS lo FROM scores) AS b"
        " GROUP BY lo ORDER BY lo"
    )
    sql_widths = widths.to_arrow().to_pylist()
    print(sql_widths)

# pandas-shaped: komira.cut labels the bins of a list of edges ([lo, hi) with
# right=False), and // and % on a Series are Python's floor division and
# remainder, so score - score % 20 and score // 20 * 20 both start the bin.
df = komira.read_csv("scores.csv")
edges = [float("-inf"), 70, 90, float("inf")]
graded = df.assign(grade=komira.cut(df["score"], edges, right=False, labels=["C", "B", "A"]))
assert graded.sort_values("id")[["id", "grade"]].materialize().to_arrow().to_pylist() == sql_grades
for start in (df["score"] - df["score"] % 20, df["score"] // 20 * 20):
    binned = df.assign(lo=start).groupby("lo").agg(n=("lo", "count"))
    assert binned.sort_values("lo").materialize().to_arrow().to_pylist() == sql_widths

# polars-shaped: when / then / otherwise.
score = pl.col("score")
grade = (
    pl.when(score >= 90).then(pl.lit("A"))
    .when(score >= 70).then(pl.lit("B"))
    .otherwise(pl.lit("C"))
)
lf = pl.scan_csv("scores.csv").select("id", grade.alias("grade")).sort("id")
print(lf.collect().to_arrow().column("grade").to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'grade': 'A'}, {'id': 2, 'grade': 'B'}, {'id': 3, 'grade': 'C'}, {'id': 4, 'grade': 'B'}, {'id': 5, 'grade': 'C'}, {'id': 6, 'grade': 'B'}, {'id': 7, 'grade': 'A'}]
[{'lo': 40, 'n': 2}, {'lo': 60, 'n': 2}, {'lo': 80, 'n': 2}, {'lo': 100, 'n': 1}]
['A', 'B', 'C', 'B', 'C', 'B', 'A']
```

## Notes

- `CASE WHEN` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `ELSE` value, or NULL without an `ELSE`; a NULL score matches no `>=` test.
- `score - score % 20` keeps integers integer. `/` on integers answers a double in SQL, so `floor(score / 20) * 20` gives `80.0`, not `80`.
- The polars-shaped `otherwise` is required. Wrap the labels in `pl.lit`: polars reads a bare string in `then` as a column name, so the same code then runs on polars too.
- `komira.cut(series, edges, right=False, labels=[...])` takes a list of edges, `float("-inf")` and `float("inf")` open ends included, and one label per range; a value in no range, or missing, is missing. Without `right=False` a range holds its upper edge, as in pandas. It does not find edges from a count (`bins=3`) or label with intervals (`labels=None`): both are refused by name. The example checks its grades equal the SQL grades.
- `%` and `//` on a Series are Python's remainder and floor division, so `score - score % 20` and `score // 20 * 20` are the same bin start; the example checks both against the SQL widths.
- Sort the counts (`ORDER BY lo`): rows of a `GROUP BY` come back in no promised order.

## Related

- How do I count the rows of a table? (rank 62, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56, works)
- How do I convert a column to numbers, turning bad values into null? (rank 60, works; no page yet)
