from pathlib import Path

import komira
import komira.pl as pl

Path("people.csv").write_text("id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Oslo\n")

# pandas-shaped: materialize() runs the frame, to_arrow() reads the answer into
# an Arrow table, and to_pylist() makes one dict per row.
df = komira.read_csv("people.csv")
table = df[["id", "name"]].sort_values("id").materialize().to_arrow()
print(table.to_pylist())

# The other shape: one list per column.
print(table.to_pydict())

# Every column, in the frame's order.
print(df.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: collect() runs the frame.
lf = pl.scan_csv("people.csv").sort("id")
print(lf.collect().to_arrow().to_pylist())
