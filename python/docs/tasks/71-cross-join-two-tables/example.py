from pathlib import Path

import komira

Path("sizes.csv").write_text("size\nS\nM\nL\n")
Path("colors.csv").write_text("color,code\nred,1\nblue,2\n")

# pandas-shaped: merge with how="cross" takes no keys and pairs every row of
# one frame with every row of the other.
sizes = komira.read_csv("sizes.csv")
colors = komira.read_csv("colors.csv")
crossed = sizes.merge(colors, how="cross")
pairs = crossed[["size", "color"]].sort_values(["size", "color"])
print(pairs.materialize().to_arrow().to_pylist())

# The number of pairs is the number of rows of the cross join.
n = crossed.agg(n=("size", "size"))
print(n.materialize().to_arrow().to_pylist())

# Every column of both frames is kept.
both = crossed.sort_values(["size", "color"])
print(both.materialize().to_arrow().to_pylist())
