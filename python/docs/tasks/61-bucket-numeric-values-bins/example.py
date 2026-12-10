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
