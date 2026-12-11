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
