from pathlib import Path

import komira
from komira import pl

Path("people.csv").write_text(
    "id,name,city\n"
    "1,Ana,Oslo\n"
    "2,Bo,Rome\n"
    "1,Ana,Oslo\n"
    "3,Cy,Oslo\n"
    "2,Bo,Rome\n"
    "4,Ana,Lima\n"
)

# pandas-shaped: drop_duplicates() drops rows equal on every column.
df = komira.read_csv("people.csv")
print(df.drop_duplicates().sort_values("id").materialize().to_arrow().to_pylist())

# One chosen row per name: rank(method="first") numbers the rows of each name
# in the frame's sort order, and number 1 is kept. Sorted by id descending it
# keeps the highest id of each name; sorted by id, the lowest.
newest = df.sort_values(["name", "id"], ascending=[True, False])
newest = newest[newest.groupby("name")["id"].rank(method="first", ascending=False) == 1]
print(newest.materialize().to_arrow().to_pylist())
oldest = df.sort_values("id")
oldest = oldest[oldest.groupby("name")["id"].rank(method="first") == 1]
first = oldest.materialize().to_arrow().to_pylist()
print(first)

# On whole rows keep="first" and keep="last" keep the same rows; keep=False
# drops every copy.
print(df.drop_duplicates(keep="last").sort_values("id").materialize().to_arrow().to_pylist())
print(df.drop_duplicates(keep=False).sort_values("id").materialize().to_arrow().to_pylist())

# One whole row per name: subset= compares only the named columns. Any one row
# of each name is kept (a plan has no row order), so print the names and columns.
one = df.drop_duplicates(subset=["name"]).sort_values("name").materialize().to_arrow().to_pylist()
print([r["name"] for r in one], list(one[0]))

# keep=False keeps the rows whose name no other row has; duplicated() marks rows.
print(df.drop_duplicates(subset=["name"], keep=False).materialize().to_arrow().to_pylist())
print(df[df.duplicated("name", keep=False)].sort_values("id").materialize().to_arrow().to_pylist())

# Only the names: select the column first.
print(df[["name"]].drop_duplicates().sort_values("name").materialize().to_arrow().to_pylist())

# polars-shaped: unique() on whole rows, or on a subset of columns.
lf = pl.scan_csv("people.csv")
print(lf.unique().sort("id").collect().to_arrow().to_pylist())
print(lf.unique(subset=["name"]).select("name").sort("name").collect().to_arrow().to_pylist())

# rank("ordinal") over each name of the frame sorted by id keeps the lowest id,
# the rows the pandas-shaped rank kept above.
first_rows = lf.sort("id").filter(pl.col("id").rank("ordinal").over("name") == 1)
assert first_rows.collect().to_arrow().to_pylist() == first
