from pathlib import Path

import komira
from komira import pl

Path("products.csv").write_text(
    "id,name\n"
    "1,Red Widget\n"
    "2,blue widget\n"
    "3,Gadget (large)\n"
    "4,Widget Pro\n"
    "5,Gizmo\n"
)

# pandas-shaped: a boolean Series of str.contains picks the rows; regex=False
# searches for the text, not a regular expression. The match is case-sensitive.
df = komira.read_csv("products.csv")
widget = df[df["name"].str.contains("Widget", regex=False)]
print(widget[["id"]].sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: filter with str.contains(literal=True), and the other forms.
lf = pl.scan_csv("products.csv")
literal = lf.filter(pl.col("name").str.contains("(large)", literal=True)).select("id")
print(literal.collect().to_arrow().to_pylist())

# Case-insensitive: lower-case the column, then look for the lower-case text.
ci = lf.filter(pl.col("name").str.to_lowercase().str.contains("widget", literal=True)).select("id")
print(ci.sort("id").collect().to_arrow().to_pylist())

starts = lf.filter(pl.col("name").str.starts_with("Widget")).select("id")
print(starts.collect().to_arrow().to_pylist())

# The same on the pandas-shaped frame, keeping every column.
hit = df[df["name"].str.contains("(large)", regex=False)]
print(hit.materialize().to_arrow().to_pylist())

ci = df[df["name"].str.contains("widget", case=False)]
print(ci.sort_values("id").materialize().to_arrow().to_pylist())

starts = df[df["name"].str.startswith("Widget")]
print(starts.materialize().to_arrow().to_pylist())
