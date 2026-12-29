# How do I make a pivot table?

On the pandas-shaped frame, `df.pivot_table(index=..., columns=..., values=..., aggfunc=...)` makes one column per value of `columns` and one row per value of `index`; `komira.pl`'s `LazyFrame.pivot` does it for a list of values you name, and a conditional sum per column (`when/then/otherwise`) does it by hand.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A conditional sum per new column, `pl.when(product == "pen").then(amount).otherwise(0)` summed per group, is the by-hand form: a pair that never occurs is 0, as the first line of `expected_output.txt` shows.
- `df.pivot_table(index="region", columns="product", values="amount", aggfunc="sum")` gives one row per region and one column per product, missing where a pair never occurs (the second line of `expected_output.txt`); `fill_value=0` gives 0 there instead (the third line). `aggfunc` is `"sum"`, `"mean"`, `"count"`, `"min"`, `"max"` or `len`. The product values are not listed: the call runs one small query for the distinct values of `columns` (at most 10,000), and the frame it returns reads the file again when it runs. Several `values` or `columns`, `margins=True`, `dropna=False` and the like are refused by name. `unstack` is not supported.
- `LazyFrame.pivot("product", on_columns=["pen", "ink"], index="region", values="amount", aggregate_function="sum")` in `komira.pl` runs no query, since the new columns' values are given; a pair that never occurs sums to 0, as in polars. `example.py` checks it equals the by-hand rows it prints, the first line of `expected_output.txt`.

## Related

- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
