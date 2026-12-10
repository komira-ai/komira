from pathlib import Path

import komira
import komira.pl as kpl

Path("readings.csv").write_text("id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n")
Path("bands.csv").write_text("band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n")

with komira.Session() as s:
    s.register_csv("readings", "readings.csv")
    s.register_csv("bands", "bands.csv")

    # A range join: ON takes a condition between the two tables, not only
    # an equality. BETWEEN includes both bounds.
    banded = s.sql(
        "SELECT r.id AS id, r.reading AS reading, b.band AS band"
        " FROM readings AS r JOIN bands AS b"
        " ON r.reading BETWEEN b.lo AND b.hi ORDER BY r.id"
    )
    banded_rows = banded.to_arrow().to_pylist()
    print(banded_rows)

    # The same join with two comparisons: here the upper bound is excluded.
    half_open = s.sql(
        "SELECT r.id AS id, b.band AS band"
        " FROM readings AS r JOIN bands AS b"
        " ON r.reading >= b.lo AND r.reading < b.hi ORDER BY r.id"
    )
    half_open_rows = half_open.to_arrow().to_pylist()
    print(half_open_rows)

# pandas-shaped: pandas merges on equal keys only, so pair every reading with
# every band (how="cross") and keep the pairs where the reading is between the
# band's bounds. between() counts both bounds; inclusive="left" leaves out the
# upper one. The rows are the ones the SQL above gives.
readings = komira.read_csv("readings.csv")
bands = komira.read_csv("bands.csv")
pairs = readings.merge(bands, how="cross")
inside = pairs[pairs["reading"].between(pairs["lo"], pairs["hi"])]
got = inside[["id", "reading", "band"]].sort_values("id").materialize()
assert got.to_arrow().to_pylist() == banded_rows
inside = pairs[pairs["reading"].between(pairs["lo"], pairs["hi"], inclusive="left")]
got = inside[["id", "band"]].sort_values("id").materialize()
assert got.to_arrow().to_pylist() == half_open_rows

# polars-shaped: join_where keeps the pairs for which every condition holds.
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
