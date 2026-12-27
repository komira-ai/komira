from pathlib import Path

import komira
from komira import pl

# Sales per store and day, not in order.
Path("sales.csv").write_text(
    "store,day,amount\n"
    "north,2,30\n"
    "south,1,5\n"
    "north,1,10\n"
    "south,2,15\n"
    "north,3,20\n"
)

# polars-shaped: cum_sum over each store of the frame sorted by store and day.
lf = pl.scan_csv("sales.csv").sort(["store", "day"])
lf = lf.with_columns(pl.col("amount").cum_sum().over("store").alias("running"))
for row in lf.collect().to_arrow().to_pylist():
    print(row)

# pandas-shaped: sort, then cumsum within each group.
df = komira.read_csv("sales.csv").sort_values(["store", "day"])
df["running"] = df.groupby("store")["amount"].cumsum()
print(df.materialize().to_arrow().to_pylist())
