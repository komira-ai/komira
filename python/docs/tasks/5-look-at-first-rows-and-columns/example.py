from pathlib import Path

import komira
import komira.pl as kpl

# A small CSV file: the last fare is empty, so it reads as NULL.
Path("trips.csv").write_text(
    "id,city,km,fare\n"
    "1,Oslo,3,12.5\n"
    "2,Lima,8,20.0\n"
    "3,Oslo,5,7.5\n"
    "4,Rome,2,30.0\n"
    "5,Lima,11,\n"
)

# pandas-shaped: the row count is a reduction, and "size" counts the rows.
df = komira.read_csv("trips.csv")
print(df.agg(n=("id", "size")).materialize().to_arrow().to_pylist())

# The first rows of a sorted frame, one dict per row. An unsorted frame has
# no first rows.
first = df.sort_values("id").head(2).materialize().to_arrow().to_pylist()
for row in first:
    print(row)

# The column names and types are known without running a query.
print(df.columns)
print(df.dtypes["id"], df.dtypes["km"], df.dtypes["fare"])
print(first)

# "size" counts every row whichever column it names, even one with a NULL;
# count() counts the values that are not NULL in each column.
print(df.agg(n=("fare", "size")).materialize().to_arrow().to_pylist())
print(df.count().materialize().to_arrow().to_pylist())

# polars-shaped: the same, with kpl.len() for the row count.
lf = kpl.scan_csv("trips.csv")
print(lf.columns)
print(lf.sort("id").head(2).collect().to_arrow().to_pylist())
print(lf.select(kpl.len()).collect().to_arrow().to_pylist())
