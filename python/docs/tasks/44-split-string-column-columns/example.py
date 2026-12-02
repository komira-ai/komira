from pathlib import Path

import komira

Path("people.csv").write_text("id,full_name\n1,Ana Smith\n2,Bo Lee\n3,Cy\n")

# SQL: one regexp_extract per part, each taking one capture group of the
# same pattern. A part the string lacks is ''.
with komira.Session() as s:
    s.register_csv("people", "people.csv")
    sql = (
        "SELECT id,"
        " regexp_extract(full_name, '^(\\S+) ?(.*)$', 1) AS first,"
        " regexp_extract(full_name, '^(\\S+) ?(.*)$', 2) AS last"
        " FROM people ORDER BY id"
    )
    for row in s.sql(sql).to_arrow().to_pylist():
        print(row)

# pandas-shaped: str.split with n= gives a frame of n + 1 columns, named "0",
# "1", ..., "n"; the last holds what follows the n-th separator. A name with no
# second part has a missing value there, not ''.
df = komira.read_csv("people.csv")
parts = df["full_name"].str.split(" ", n=1, expand=True)
parts = parts.rename(columns={"0": "first", "1": "last"})
print(parts.sort_values("first").materialize().to_arrow().to_pylist())
