from pathlib import Path

import komira

Path("contacts.csv").write_text(
    "id,contact\n"
    "1,ana@shop.example\n"
    "2,bo@mail.example\n"
    "3,no email\n"
    "4,cy@shop.example\n"
)

# pandas-shaped: Series.str.extract with one capture group and expand=False
# returns the text of that group.
df = komira.read_csv("contacts.csv")
df = df.assign(domain=df["contact"].str.extract(r"@([a-z.]+)", expand=False))
print(df[["id", "domain"]].sort_values("id").materialize().to_arrow().to_pylist())

# The new column sits beside the others.
print(df.sort_values("id").materialize().to_arrow().to_pylist())
