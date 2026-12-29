# How do I make a pivot table?

In SQL, `PIVOT (sum(amount) FOR product IN ('pen', 'ink'))` makes one column per listed value and one row per value of the other columns; a `CASE WHEN` per column does the same by hand. on the pandas-shaped frame, `df.pivot_table(index=..., columns=..., values=..., aggfunc=...)` does it, and `komira.pl`'s `LazyFrame.pivot` does it for a list of values you name.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `PIVOT` groups by every column it does not name: here `region`, since `product` is the FOR column and `amount` is inside the aggregate. Select the columns you want in a derived table first (`FROM (SELECT ...) PIVOT (...)`) to group by fewer.
- The new columns are the values listed after `IN`, named by them (`'pen' AS p` renames one); komira does not discover them from the data, so the statement form `PIVOT sales ON product USING sum(amount)` is refused. A product not listed adds no column, and its rows still form their group.
- A pair that never occurs is NULL with `PIVOT` (`north` has no `pen`), and 0 with the `CASE WHEN ... ELSE 0` form; `count` gives 0 in both.
- The value pivoted must be a BIGINT or a DOUBLE, or be counted: `PIVOT (max(name) ...)` over a text column is refused by name, since the empty cell would be a text NULL, which komira's plans cannot carry yet.
- In SQL the sum of an integer column comes back as a `Decimal`; the polars-shaped frame returns integers.
- `df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum")` is the `PIVOT` rows: one row per region, one column per product, missing where a pair never occurs; `fill_value=0` is the `ELSE 0` rows. `aggfunc` is `"sum"`, `"mean"`, `"count"`, `"min"`, `"max"` or `len`. The product values are not listed: the call runs one small query for the distinct values of `columns` (at most 10,000), and the frame it returns reads the file again when it runs. Several `values` or `columns`, `margins=True`, `dropna=False` and the like are refused by name. `unstack` is not supported.
- `LazyFrame.pivot("product", on_columns=["pen", "ink"], index="region", values="amount", aggregate_function="sum")` in `komira.pl` runs no query, since the new columns' values are given; a pair that never occurs sums to 0, as in polars. `example.py` checks it equals the polars-shaped rows it prints, the third line of `expected_output.txt`.

## Related

- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
