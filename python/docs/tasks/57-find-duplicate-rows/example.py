from pathlib import Path

import komira
from komira import pl

Path("people.csv").write_text(
    "id,name,email\n"
    "1,Ana,ana@example.com\n"
    "2,Bo,bo@example.com\n"
    "3,Ana B,ana@example.com\n"
    "4,Cy,cy@example.com\n"
    "5,Bo,bo@example.com\n"
    "6,Bo,bo@example.com\n"
)

df = komira.read_csv("people.csv")

# pandas-shaped: group by the columns that define a duplicate and keep groups seen twice or more.
counts = df.groupby("email").agg(n=("id", "count"))
print(counts[counts["n"] > 1].sort_values("email").materialize().to_arrow().to_pylist())

# A grouped count on every row keeps every row of each duplicated group, whole.
dups = df[df.groupby("email")["id"].transform("count") > 1]
print(dups.sort_values("id").materialize().to_arrow().to_pylist())

# Only the extra copies: number the rows of each (name, email) group by id and keep the later ones.
extra = df[df.groupby(["name", "email"])["id"].rank(method="min") > 1]
print(extra.sort_values("id").materialize().to_arrow().to_pylist())

# duplicated(keep=False) marks every row of a duplicated group, as the grouped count does.
print(df[df.duplicated("email", keep=False)].sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: a window count over the key.
lf = pl.scan_csv("people.csv")
print(lf.filter(pl.len().over("email") > 1).sort("id").collect().to_arrow().to_pylist())
