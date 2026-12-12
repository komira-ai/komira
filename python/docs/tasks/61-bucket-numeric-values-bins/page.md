# How do I bucket numeric values into bins?

On a pandas-shaped frame, `komira.cut` labels the ranges of a list of edges, and `//` and `%` give bins of equal width; on a polars-shaped one, `when(...).then(...).otherwise(...)` labels each range.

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

# pandas-shaped: komira.cut labels the bins of a list of edges ([lo, hi) with
# right=False).
df = komira.read_csv("scores.csv")
edges = [float("-inf"), 70, 90, float("inf")]
graded = df.assign(grade=komira.cut(df["score"], edges, right=False, labels=["C", "B", "A"]))
print(graded.sort_values("id")[["id", "grade"]].materialize().to_arrow().to_pylist())

# Bins of equal width, here 20: // and % on a Series are Python's floor division
# and remainder, so score // 20 * 20 and score - score % 20 both start the bin.
widths = []
for start in (df["score"] // 20 * 20, df["score"] - df["score"] % 20):
    binned = df.assign(lo=start).groupby("lo").agg(n=("lo", "count"))
    widths.append(binned.sort_values("lo").materialize().to_arrow().to_pylist())
assert widths[0] == widths[1]
print(widths[0])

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

- `komira.cut(series, edges, right=False, labels=[...])` takes a list of edges, `float("-inf")` and `float("inf")` open ends included, and one label per range; a value in no range, or missing, is missing. Without `right=False` a range holds its upper edge, as in pandas. It does not find edges from a count (`bins=3`) or label with intervals (`labels=None`): both are refused by name.
- `%` and `//` on a Series are Python's remainder and floor division, so `score - score % 20` and `score // 20 * 20` are the same bin start; the example checks that the two give the same counts. Both keep integers integer: `/` answers a float, so `score / 20 * 20` is not a bin start.
- The polars-shaped `when` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `otherwise` value; a missing score matches no `>=` test.
- The polars-shaped `otherwise` is required. Wrap the labels in `pl.lit`: polars reads a bare string in `then` as a column name, so the same code then runs on polars too.
- Sort the counts (`sort_values("lo")`): the rows of a `groupby` come back in no promised order.

## Related

- How do I count the rows of a table? (rank 62, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56, works)
- How do I convert a column to numbers, turning bad values into null? (rank 60, works; no page yet)
