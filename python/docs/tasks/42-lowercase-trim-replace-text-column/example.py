from pathlib import Path

import komira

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
