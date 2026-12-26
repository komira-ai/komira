from pathlib import Path

import komira

Path("sales.csv").write_text(
    "region,rep,amount\n"
    "east,Ana,120\n"
    "east,Bo,80\n"
    "west,Cy,50\n"
    "west,Di,150\n"
    "west,Ed,100\n"
    "north,Flo,200\n"
)

# pandas-shaped: transform("sum") puts each row's group total beside it;
# divide by it, then round to one decimal.
df = komira.read_csv("sales.csv")
df["pct"] = (df["amount"] / df.groupby("region")["amount"].transform("sum") * 100).round(1)
print(df.sort_values(["region", "rep"]).materialize().to_arrow().to_pylist())

# The group total as a column of its own: the frame's columns, then the new one.
totals = komira.read_csv("sales.csv")
totals["total"] = totals.groupby("region")["amount"].transform("sum")
print(totals.sort_values("rep").materialize().to_arrow().to_pylist())

for row in df.sort_values("rep").materialize().to_arrow().to_pylist():
    print(row["rep"], row["pct"])
