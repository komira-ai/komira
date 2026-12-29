import sys
from pathlib import Path

import komira
import komira.pl as pl

Path("items.csv").write_text("name,price,qty\nana,10.5,4\nbo,3.25,9\ncy,8,16\n")

# A Python function of your own lives in a module of its own: komira's worker
# processes import it from a copy of that module when the frame runs (a lambda
# is refused). Here the example writes the module and puts its directory on
# sys.path.
Path("pricing.py").write_text("def with_tax(price: float) -> float:\n    return round(price * 1.2, 2)\n")
sys.path.insert(0, str(Path.cwd()))
from pricing import with_tax  # noqa: E402

# pandas-shaped: arithmetic and .str methods on a column, then assign.
df = komira.read_csv("items.csv")
df = df.assign(shout=df["name"].str.upper(), double_price=df["price"] * 2)
print(df.sort_values("name").materialize().to_arrow().to_pylist())

# pandas-shaped: your own function on every value with Series.apply.
df = komira.read_csv("items.csv").sort_values("name")
df = df.assign(with_tax=df["price"].apply(with_tax))
print(df.materialize().to_arrow().to_pylist())

# polars-shaped: expressions in with_columns.
lf = pl.scan_csv("items.csv").with_columns(
    pl.col("name").str.to_uppercase().alias("shout"),
    (pl.col("price") * 2).alias("double_price"),
)
print(lf.sort("name").collect().to_arrow().to_pylist())

# polars-shaped: map_elements calls the same function on each value.
taxed = pl.scan_csv("items.csv").with_columns(
    pl.col("price").map_elements(with_tax, return_dtype="float64").alias("with_tax")
)
print(taxed.columns, taxed.collect_schema()["with_tax"])
