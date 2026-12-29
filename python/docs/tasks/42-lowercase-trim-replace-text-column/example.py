from pathlib import Path

import komira
import komira.pl as kpl

Path("people.csv").write_text(
    "id,name\n"
    '1,"  Ana SMITH "\n'
    "2,bo-JONES\n"
    '3," cy   LEE"\n'
)

# pandas-shaped: .str.strip(), .str.lower() and .str.replace() chain on the
# column; assigning the result replaces it.
df = komira.read_csv("people.csv")
df["name"] = df["name"].str.strip().str.lower().str.replace("-", " ", regex=False)
print(df.sort_values("id").materialize().to_arrow().to_pylist())

# regex=True takes a regular expression: [-_] replaces a hyphen or an underscore.
df = komira.read_csv("people.csv")
df = df.assign(name=df["name"].str.strip().str.lower().str.replace(r"[-_]", " ", regex=True))
print(df.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: str.strip_chars() and str.to_lowercase(), then str.replace()
# of the first match (str.replace_all() replaces every match).
lf = kpl.scan_csv("people.csv").with_columns(kpl.col("name").str.strip_chars().str.to_lowercase())
lf = lf.with_columns(kpl.col("name").str.replace("-", " ", literal=True))
print(lf.sort("id").collect().to_arrow().to_pylist())
