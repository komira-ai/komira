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

# SQL PIVOT: one column per listed product, one output row per region.
with komira.Session() as s:
    s.register_csv("sales", "sales.csv")
    wide = s.sql(
        "SELECT * FROM sales PIVOT (sum(amount) FOR product IN ('pen', 'ink'))"
        " ORDER BY region"
    )
    sql_pivot = wide.to_arrow().to_pylist()
    print(sql_pivot)

    # The same table with one conditional sum per new column; ELSE 0 turns
    # a missing pair into 0.
    wide = s.sql(
        "SELECT region,"
        " sum(CASE WHEN product = 'pen' THEN amount ELSE 0 END) AS pen,"
        " sum(CASE WHEN product = 'ink' THEN amount ELSE 0 END) AS ink"
        " FROM sales GROUP BY region ORDER BY region"
    )
    sql_filled = wide.to_arrow().to_pylist()
    print(sql_filled)

# polars-shaped: the same conditional sums with when/then/otherwise.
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

# pandas-shaped: pivot_table(index, columns, values, aggfunc) is the PIVOT
# statement; a pair that never occurs is missing, or fill_value where given.
# It runs one small query at the call to find the distinct products.
df = komira.read_csv("sales.csv")
table = df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum")
assert table.materialize().to_arrow().to_pylist() == sql_pivot
filled = df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum", fill_value=0)
assert filled.materialize().to_arrow().to_pylist() == sql_filled

# polars-shaped: LazyFrame.pivot is given the new columns' values, so it
# runs no query; a pair that never occurs sums to 0.
pivoted = pl.scan_csv("sales.csv").pivot(
    "product", on_columns=["pen", "ink"], index="region", values="amount", aggregate_function="sum"
)
assert pivoted.sort("region").collect().to_arrow().to_pylist() == polars_rows
