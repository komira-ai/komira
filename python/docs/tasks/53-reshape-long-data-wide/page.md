# How do I reshape long data to wide?

In SQL, `PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))` makes one column per listed value, grouped by the other columns; on the pandas-shaped frame, `df.pivot(index="name", columns="quarter", values="score")`, or a merge of one filtered frame per new column.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `PIVOT` groups by every column it does not name (`name`; `quarter` is the FOR column and `score` is inside the aggregate) and names each new column by its value. A name with no row for a quarter gets NULL (`Bo` has no `q2`, `Cy` has no `q3`). With more than one row per name and quarter, use `sum` or another aggregate in place of `max`.
- The new column names are the values listed after `IN`; komira does not read them from the data, so the statement form `PIVOT scores ON quarter USING max(score)` is refused. The value pivoted must be a BIGINT or a DOUBLE: over a text value, `max` is refused by name.
- `max(CASE WHEN quarter = 'q1' THEN score END)` per column is the same table by hand. An aggregate's `FILTER (WHERE ...)` clause is refused today, so `CASE WHEN` is the form to use there.
- `df.pivot(index="name", columns="quarter", values="score")` reads the quarters from the data: it runs two small queries at the call, one for the distinct quarters and one that checks no name has two rows for a quarter (`ValueError: Index contains duplicate entries, cannot reshape`, as in pandas). The frame it returns reads the file again when it runs. A missing quarter value, or `index` and `values` given as lists, is refused by name; for several rows per cell use `pivot_table` with an `aggfunc`. A missing quarter is a null.
- The same table by hand is a left `merge` of each quarter's rows onto the distinct row keys.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52, works)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
