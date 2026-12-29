from pathlib import Path

import komira
from komira import pl

Path("sales.csv").write_text(
    "region,rep,amount\n"
    "east,Ana,120\n"
    "east,Bo,80\n"
    "east,Cy,200\n"
    "east,Di,150\n"
    "west,Ed,90\n"
    "west,Flo,60\n"
    "west,Gus,300\n"
    "north,Hal,50\n"
)

# pandas-shaped: rank(method="first") numbers the rows of each group: on a
# sorted frame, tied values take the sort's order, so the cut keeps N rows.
df = komira.read_csv("sales.csv")
by_amount = df.sort_values(["region", "amount"], ascending=[True, False])
row_number = by_amount.groupby("region")["amount"].rank(method="first", ascending=False)
top2 = by_amount[row_number <= 2].materialize().to_arrow().to_pylist()
print(top2)

# rank(method="min") gives tied rows the same rank, so a tie at the cut keeps
# every tied row; here there is no tie, and the rows are the same.
rank = df.groupby("region")["amount"].rank(method="min", ascending=False)
top2_min = df[rank <= 2].sort_values(["region", "amount"], ascending=[True, False])
print(top2_min.materialize().to_arrow().to_pylist())

# polars-shaped: rank("ordinal") over each region of the sorted frame.
lf = pl.scan_csv("sales.csv").sort(["region", "amount"], descending=[False, True])
lf = lf.filter(pl.col("amount").rank("ordinal", descending=True).over("region") <= 2)
assert lf.collect().to_arrow().to_pylist() == top2
