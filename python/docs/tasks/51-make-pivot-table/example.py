from pathlib import Path

import komira
from komira import pl

Path("sales.csv").write_text(
    "region,product,amount\n"
    "east,pen,10\n"
    "east,ink,5\n"
    "west,pen,7\n"
    "west,pen,3\n"
    "north,ink,9\n"
)

# polars-shaped: one conditional sum per new column with when/then/otherwise.
pen = pl.when(pl.col("product") == "pen").then(pl.col("amount")).otherwise(0)
ink = pl.when(pl.col("product") == "ink").then(pl.col("amount")).otherwise(0)
wide = (
    pl.scan_csv("sales.csv")
    .group_by("region")
    .agg(pen.sum().alias("pen"), ink.sum().alias("ink"))
    .sort("region")
    .collect()
)
polars_rows = wide.to_arrow().to_pylist()
print(polars_rows)

# pandas-shaped: pivot_table(index, columns, values, aggfunc) makes one column
# per product; a pair that never occurs is missing, or fill_value where given.
# It runs one small query at the call to find the distinct products.
df = komira.read_csv("sales.csv")
table = df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum")
table_rows = table.materialize().to_arrow().to_pylist()
print(table_rows)
assert table_rows == [
    {"region": "east", "pen": 10, "ink": 5},
    {"region": "north", "pen": None, "ink": 9},
    {"region": "west", "pen": 10, "ink": None},
]
filled = df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum", fill_value=0)
filled_rows = filled.materialize().to_arrow().to_pylist()
print(filled_rows)
assert filled_rows == polars_rows

# polars-shaped: LazyFrame.pivot is given the new columns' values, so it
# runs no query; a pair that never occurs sums to 0.
pivoted = pl.scan_csv("sales.csv").pivot(
    "product", on_columns=["pen", "ink"], index="region", values="amount", aggregate_function="sum"
)
assert pivoted.sort("region").collect().to_arrow().to_pylist() == polars_rows
