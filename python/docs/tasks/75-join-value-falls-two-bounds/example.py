from pathlib import Path

import komira
import komira.pl as kpl

Path("readings.csv").write_text("id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n")
Path("bands.csv").write_text("band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n")

# pandas-shaped: pandas merges on equal keys only, so pair every reading with
# every band (how="cross") and keep the pairs where the reading is between the
# band's bounds. between() counts both bounds; inclusive="left" leaves out the
# upper one.
readings = komira.read_csv("readings.csv")
bands = komira.read_csv("bands.csv")
pairs = readings.merge(bands, how="cross")
inside = pairs[pairs["reading"].between(pairs["lo"], pairs["hi"])]
got = inside[["id", "reading", "band"]].sort_values("id").materialize()
banded_rows = got.to_arrow().to_pylist()
print(banded_rows)
inside = pairs[pairs["reading"].between(pairs["lo"], pairs["hi"], inclusive="left")]
got = inside[["id", "band"]].sort_values("id").materialize()
half_open_rows = got.to_arrow().to_pylist()
print(half_open_rows)

# polars-shaped: join_where keeps the pairs for which every condition holds;
# the rows are the ones the pandas-shaped frame gives.
lf = kpl.scan_csv("readings.csv").join_where(
    kpl.scan_csv("bands.csv"), kpl.col("reading").is_between(kpl.col("lo"), kpl.col("hi"))
)
got = lf.select("id", "reading", "band").sort("id").collect()
assert got.to_arrow().to_pylist() == banded_rows
lf = kpl.scan_csv("readings.csv").join_where(
    kpl.scan_csv("bands.csv"), kpl.col("reading") >= kpl.col("lo"), kpl.col("reading") < kpl.col("hi")
)
got = lf.select("id", "band").sort("id").collect()
assert got.to_arrow().to_pylist() == half_open_rows
