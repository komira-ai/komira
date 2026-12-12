from pathlib import Path

import komira
import komira.pl as kpl

# Bo has no middle initial: an empty field, which read_csv reads as missing.
Path("people.csv").write_text(
    "id,first,middle,last\n"
    "1,Ana,Q,Diaz\n"
    "2,Bo,,Lee\n"
    "3,Cy,R,Ito\n"
)

df = komira.read_csv("people.csv")

# + joins string columns and text row by row.
df["name"] = df["first"] + " " + df["last"]

# str.cat joins a column with others, sep between them. A missing value on
# any side gives a missing result, as in pandas.
df["full"] = df["first"].str.cat([df["middle"], df["last"]], sep=" ")

# na_rep stands in for a missing value.
df["full_or_dash"] = df["first"].str.cat([df["middle"], df["last"]], sep=" ", na_rep="-")

for row in df.sort_values("id").materialize().to_arrow().to_pylist():
    print(row)

# polars-shaped: concat_str with ignore_nulls=True skips a missing value.
lf = kpl.scan_csv("people.csv")
spaced = lf.select(
    "id", kpl.concat_str(["first", "middle", "last"], separator=" ", ignore_nulls=True).alias("name")
).sort("id")
print(spaced.collect().to_arrow().to_pylist())
