from pathlib import Path

import komira

# A small CSV file to read: an empty field reads as NULL.
Path("people.csv").write_text(
    "id,name,city,score\n"
    "1,Ana,Oslo,9.5\n"
    "2,Bo,Lima,7.0\n"
    "3,Cy,Oslo,\n"
)

# pandas-shaped: komira.read_csv infers the column names and types now
# and reads the rows when the frame runs. Each row is a dict.
df = komira.read_csv("people.csv")
rows = df.sort_values("id").materialize().to_arrow().to_pylist()
for row in rows:
    print(row)
print(df.columns)
print(df.dtypes["id"], df.dtypes["score"])
print(rows)

# Another delimiter: one ASCII character between fields.
Path("people.tsv").write_text("id\tname\n1\tAna\n2\tBo\n")
tsv = komira.read_csv("people.tsv", sep="\t")
print(tsv.sort_values("id").materialize().to_arrow().to_pylist())
