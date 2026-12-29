from pathlib import Path

import komira
import komira.pl as pl

Path("sales.csv").write_text(
    "region,product,units\n"
    "east,apple,10\n"
    "east,pear,5\n"
    "west,apple,7\n"
    "west,pear,3\n"
)
Path("prices.csv").write_text(
    "region,product,price\n"
    "east,apple,2\n"
    "east,pear,4\n"
    "west,apple,3\n"
    "north,apple,9\n"
)

# pandas-shaped: merge(on=[...]) names every key; a key named alike on both
# sides appears once. Selecting columns names the ones you want.
sales = komira.read_csv("sales.csv")
prices = komira.read_csv("prices.csv")
merged = sales.merge(prices, on=["region", "product"])
chosen = merged[["region", "product", "units", "price"]]
print(chosen.sort_values(["region", "product"]).materialize().to_arrow().to_pylist())

# sort=True sorts the answer by the keys.
by_keys = sales.merge(prices, on=["region", "product"], sort=True)
print(by_keys.materialize().to_arrow().to_pylist())

# Sorting the merge with sort_values gives the same rows.
print(merged.sort_values(["region", "product"]).materialize().to_arrow().to_pylist())

# polars-shaped: join(on=[...]).
joined = pl.scan_csv("sales.csv").join(pl.scan_csv("prices.csv"), on=["region", "product"])
print(joined.sort("region", "product").collect().to_arrow().to_pylist())
