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

# pandas-shaped: crosstab counts the rows of each pair, one column per value of
# the second column, 0 for a pair that never occurs; it finds those values from
# the data.
df = komira.read_csv("tickets.csv")
counts = komira.crosstab(df["team"], df["priority"])
print(counts.materialize().to_arrow().to_pylist())

# polars-shaped: the long form, one row per pair that occurs.
long_form = (
    pl.scan_csv("tickets.csv")
    .group_by("team", "priority")
    .agg(pl.len().alias("n"))
    .sort("team", "priority")
    .collect()
)
print(long_form.to_arrow().to_pylist())

# pandas-shaped: the long form, one row per pair.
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
