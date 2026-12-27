from pathlib import Path

import komira
from komira import pl

# Two months of orders, one file each, with the same columns.
Path("jan.csv").write_text("id,name,amt\n1,Ana,9.5\n2,Bo,7.0\n")
Path("feb.csv").write_text("id,name,amt\n3,Cy,4.25\n4,Di,\n")

# pandas-shaped: komira.concat takes a list of frames and keeps every row.
jan = komira.read_csv("jan.csv")
feb = komira.read_csv("feb.csv")
both = komira.concat([jan, feb])
print(both.sort_values("id").materialize().to_arrow().to_pylist())

# Tag each row with the table it came from: assign a constant column to each
# frame, and put it first.
cols = ["month", "id", "name", "amt"]
tagged = komira.concat([jan.assign(month="jan")[cols], feb.assign(month="feb")[cols]])
print(tagged.sort_values("id").materialize().to_arrow().to_pylist())

# A frame has no row index: ignore_index=True is accepted and changes nothing.
renumbered = komira.concat([jan, feb], ignore_index=True)
print(renumbered.sort_values("id").materialize().to_arrow().to_pylist())

# polars-shaped: pl.concat stacks LazyFrames.
lazy = pl.concat([pl.scan_csv("jan.csv"), pl.scan_csv("feb.csv")])
print(lazy.sort("id").collect().to_arrow().to_pylist())
