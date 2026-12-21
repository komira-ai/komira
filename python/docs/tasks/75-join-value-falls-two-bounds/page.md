# How do I join where a value falls between two bounds?

On a pandas-shaped frame, `merge(bands, how="cross")` then the rows where `pairs["reading"].between(pairs["lo"], pairs["hi"])` pairs each row with the row whose bounds contain its value. On a polars-shaped frame, `join_where(bands, kpl.col("reading").is_between(kpl.col("lo"), kpl.col("hi")))` is the same join.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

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
