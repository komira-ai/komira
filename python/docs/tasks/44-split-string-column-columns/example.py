from pathlib import Path

import komira

Path("people.csv").write_text("id,full_name\n1,Ana Smith\n2,Bo Lee\n3,Cy\n")

# pandas-shaped: str.extract with expand=False gives one part per call, each
# taking one capture group. A part the string lacks is ''.
df = komira.read_csv("people.csv")
name = df["full_name"].str
df = df.assign(
    first=name.extract(r"^(\S+)", expand=False),
    last=name.extract(r"^\S+ ?(.*)$", expand=False),
)
for row in df[["id", "first", "last"]].sort_values("id").materialize().to_arrow().to_pylist():
    print(row)

# The new columns sit beside the others.
print(df.sort_values("id").materialize().to_arrow().to_pylist())

# pandas-shaped: str.split with n and expand=True gives a column per piece;
# df[[...]] = ... sets them. A piece a string lacks is missing, as in pandas.
df = komira.read_csv("people.csv")
df[["first", "last"]] = df["full_name"].str.split(" ", n=1, expand=True)
print(df.sort_values("id").materialize().to_arrow().to_pylist())
