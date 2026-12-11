# How do I join where a value falls between two bounds?

On a pandas-shaped frame, `merge(bands, how="cross")` then the rows where `pairs["reading"].between(pairs["lo"], pairs["hi"])` pairs each row with the row whose bounds contain its value. On a polars-shaped frame, `join_where(bands, kpl.col("reading").is_between(kpl.col("lo"), kpl.col("hi")))` is the same join.

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'reading': 5, 'band': 'low'}, {'id': 2, 'reading': 10, 'band': 'mid'}, {'id': 3, 'reading': 19, 'band': 'mid'}, {'id': 4, 'reading': 25, 'band': 'high'}]
[{'id': 1, 'band': 'low'}, {'id': 2, 'band': 'mid'}, {'id': 4, 'band': 'high'}]
```

## Notes

- `between(lo, hi)` keeps both ends, so reading 19 matches the `mid` band (10 to 19). Pass `inclusive="left"` to exclude the upper end, as the second line does; the polars-shaped form writes two comparisons.
- A reading that falls in no band (id 5) has no match, so the join drops it. If bands overlap, a reading matches every band that contains it and appears once for each.
- pandas has no range `merge`: its `merge` matches equal keys only. Pair the rows with `merge(how="cross")` and keep the pairs with `Series.between`, whose `inclusive` (`"both"`, `"neither"`, `"left"` or `"right"`) says which bounds count. It compares every reading with every band: fine for a small lookup table such as bands, slow when both sides are large.
- polars' `join_where(other, *predicates, suffix="_right")` is an inner join on conditions that need not be equalities: each predicate names the other frame's columns, a name both frames have with the suffix (`id_right`). It is a cross join filtered by the predicates, so it also compares every reading with every band.
- A missing reading or bound makes `between` and `is_between` missing (NULL), so the pair is dropped; pandas' own `between` gives `False` there, which a filter drops too.

## Related

- How do I cross join two tables? (rank 71, works)
- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- How do I join on multiple columns? (rank 73, works)
- How do I join many tables in one query? (rank 74, works)
