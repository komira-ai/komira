from pathlib import Path

import komira
import komira.pl as kpl

Path("visits.csv").write_text(
    "visit_id,city\n"
    "1,Oslo\n"
    "2,Lima\n"
    "3,Oslo\n"
    "4,Pune\n"
    "5,Lima\n"
    "6,Oslo\n"
    "7,Rome\n"
)

# pandas-shaped: group by the column and count the rows of each group with
# "size", named n here. Pune and Rome both appear once, so the city is a
# second sort key and the order is fixed.
df = komira.read_csv("visits.csv")
counts = df.groupby("city").agg(n=("visit_id", "size"))
print(counts.sort_values(["n", "city"], ascending=[False, True]).materialize().to_arrow().to_pylist())

# groupby(...).size() counts them in a column named size.
sizes = df.groupby("city").size().sort_values(["size", "city"], ascending=[False, True])
print(sizes.materialize().to_arrow().to_pylist())

# polars-shaped: group_by(...).len() counts the rows in a column named len.
lf = kpl.scan_csv("visits.csv")
lens = lf.group_by("city").len().sort("len", "city", descending=[True, False])
print(lens.collect().to_arrow().to_pylist())

# pandas' value_counts is refused, and the message says what to write.
try:
    df["city"].value_counts()
except AttributeError as e:
    print(e)
