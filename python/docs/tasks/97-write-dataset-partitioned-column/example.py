from pathlib import Path

import komira

Path("sales.csv").write_text(
    "order_id,amount,year,month\n"
    "1,120,2027,1\n"
    "2,40,2027,2\n"
    "3,75,2028,1\n"
    "4,200,2027,1\n"
)

# to_parquet with partition_cols writes one directory per (year, month) pair,
# with one file in each.
sales = komira.read_csv("sales.csv").sort_values("order_id")
sales.to_parquet("sales_by_month", partition_cols=["year", "month"])

# Read the tree back: the year and month directories become columns again.
back = komira.read_parquet("sales_by_month/**/*.parquet")
print("rows written:", back.agg(n=("order_id", "size")).materialize().to_arrow().to_pylist()[0]["n"])

# The files, named relative to the directory.
tree = Path("sales_by_month")
for name in sorted(p.relative_to(tree).as_posix() for p in tree.rglob("*.parquet")):
    print(name)

print(back[["order_id", "amount", "year", "month"]].sort_values("order_id").materialize().to_arrow().to_pylist())

# A filter on the partition columns keeps the rows of the matching directory.
january = back[(back["year"] == 2027) & (back["month"] == 1)]
print(january[["order_id"]].sort_values("order_id").materialize().to_arrow().to_pylist())
