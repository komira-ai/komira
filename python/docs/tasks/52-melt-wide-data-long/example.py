from pathlib import Path

import komira
from komira import pl

Path("scores.csv").write_text(
    "name,q1,q2,q3\n"
    "Ana,10,20,30\n"
    "Bo,5,,7\n"
    "Cy,1,2,3\n"
)

# pandas-shaped: melt, every column not in id_vars becoming rows. Without the
# missing scores: drop the rows whose score is missing.
df = komira.read_csv("scores.csv")
long = df.melt(id_vars=["name"], var_name="quarter", value_name="score")
print(long.dropna(subset=["score"]).sort_values(["name", "quarter"]).materialize().to_arrow().to_pylist())

# The same rows by hand: one frame per column, stacked with concat, which
# keeps the missing score.
parts = [
    df.assign(quarter=q)[["name", "quarter", q]].rename(columns={q: "score"})
    for q in ["q1", "q2", "q3"]
]
stacked = komira.concat(parts)
print(stacked.sort_values(["name", "quarter"]).materialize().to_arrow().to_pylist())

# melt keeps a missing score as a row too.
print(long.sort_values(["name", "quarter"]).materialize().to_arrow().to_pylist())

# polars-shaped: unpivot, the same with polars' names.
lf = pl.scan_csv("scores.csv")
long = lf.unpivot(["q1", "q2", "q3"], index="name", variable_name="quarter", value_name="score")
print(long.sort("name", "quarter").collect().to_arrow().to_pylist())

# Without the missing scores: drop the rows whose score is missing.
print(long.drop_nulls("score").sort("name", "quarter").collect().to_arrow().to_pylist())
