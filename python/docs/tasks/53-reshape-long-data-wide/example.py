from pathlib import Path

import komira
from komira import pl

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
print(wide.materialize().to_arrow().to_pylist())

# polars-shaped: LazyFrame.pivot is given the new columns' values, so it runs
# no query; a name with no row for a quarter gets a null.
wide = pl.scan_csv("scores.csv").pivot(
    "quarter", on_columns=["q1", "q2", "q3"], index="name", values="score", aggregate_function="max"
)
print(wide.sort("name").collect().to_arrow().to_pylist())
