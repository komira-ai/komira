from pathlib import Path

import komira
import komira.pl as kpl

Path("people.csv").write_text(
    "id,first,middle,last\n"
    "1,Ana,Q,Diaz\n"
    "2,Bo,,Lee\n"
    "3,Cy,R,Ito\n"
)

# polars-shaped: concat_str joins the columns with a separator.
lf = kpl.scan_csv("people.csv")
full = lf.select("id", kpl.concat_str(["first", "last"], separator=" ").alias("name")).sort("id")
print(full.collect().to_arrow().to_pylist())

# ignore_nulls=True skips a missing value and the separator beside it, so Bo,
# who has no middle name, gets no double space.
spaced = lf.select(
    "id", kpl.concat_str(["first", "middle", "last"], separator=" ", ignore_nulls=True).alias("name")
).sort("id")
print(spaced.collect().to_arrow().to_pylist())

# pandas-shaped: + joins string columns, and a row with a missing value is
# missing, as in pandas.
df = komira.read_csv("people.csv")
df["name"] = df["first"] + " " + df["last"]
print(df.sort_values("id")[["id", "name"]].materialize().to_arrow().to_pylist())

# with_columns adds the joined column beside the others; select keeps the two
# to print.
named = lf.with_columns(
    kpl.concat_str(["first", "middle", "last"], separator=" ", ignore_nulls=True).alias("name")
)
print(named.select("id", "name").sort("id").collect().to_arrow().to_pylist())
