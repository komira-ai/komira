# How do I join on multiple columns?

Name every key in `ON`, joined with `AND` (`ON a.x = b.x AND a.y = b.y`), or list the keys spelled alike on both sides in `USING (x, y)`.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows. West pear
-- has no price, and north apple has no sales.
COPY (
  SELECT 'east' AS region, 'apple' AS product, 10 AS units
  UNION ALL SELECT 'east', 'pear', 5
  UNION ALL SELECT 'west', 'apple', 7
  UNION ALL SELECT 'west', 'pear', 3
) TO 'sales.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'east' AS region, 'apple' AS product, 2 AS price
  UNION ALL SELECT 'east', 'pear', 4
  UNION ALL SELECT 'west', 'apple', 3
  UNION ALL SELECT 'north', 'apple', 9
) TO 'prices.csv' (FORMAT csv, HEADER true);

-- Put every key in ON, joined with AND. The inner join drops west pear and
-- north apple, which have no partner.
SELECT s.region AS region, s.product AS product, s.units AS units,
  p.price AS price
FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p
  ON s.region = p.region AND s.product = p.product
ORDER BY s.region, s.product;

-- Keys spelled alike on both sides can go in USING, which keeps one copy of
-- each.
SELECT region, product, units, price
FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p
  USING (region, product)
ORDER BY region, product;

-- A LEFT JOIN on both keys keeps every sale: west pear's price is NULL.
SELECT s.region AS region, s.product AS product, s.units AS units,
  p.price AS price
FROM read_csv('sales.csv') AS s LEFT JOIN read_csv('prices.csv') AS p
  ON s.region = p.region AND s.product = p.product
ORDER BY s.region, s.product;

-- On product alone, each sale matches the price of every region that sells
-- it: 2 apple sales times 3 apple prices, plus 2 pear sales times 1, is 8.
SELECT count(*) AS n
FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p
  ON s.product = p.product;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
4
region	product	units	price
east	apple	10	2
east	pear	5	4
west	apple	7	3
region	product	units	price
east	apple	10	2
east	pear	5	4
west	apple	7	3
region	product	units	price
east	apple	10	2
east	pear	5	4
west	apple	7	3
west	pear	3	NULL
n
8
```

To run the statements:

1. Save them as `example.sql` in an empty folder.
2. Python: run `pip install komira`, save the lines below as `run_sql.py` in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`, and run `node run_sql.ts` there.

<!-- include run_sql.py -->
```python
import komira

with komira.Session() as s:
    for statement in filter(str.strip, open("example.sql").read().split(";\n")):
        table = s.sql(statement).to_arrow()
        print("\t".join(table.column_names))
        for row in table.to_pylist():
            print("\t".join("NULL" if v is None else str(v) for v in row.values()))
```

<!-- include run_sql.ts -->
```typescript
import { readFileSync } from "node:fs";
import { Session } from "@komira-ai/komira";

const s = new Session();
for (const statement of readFileSync("example.sql", "utf8").split(";\n").filter((q) => q.trim())) {
  const table = await (await s.sql(statement)).toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}
s.close();
```

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 4). The files are read in the query, with `read_csv('<file>')`.
- A row joins only when every key matches: west pear has no price and north apple has no sale, so the inner join leaves both out. The left join keeps west pear, with a NULL price.
- Joining on one key of two pairs rows that differ in the other: on `product` alone, each apple sale meets all three apple prices, 8 rows where the right answer has 3.
- `ON` keeps both copies of each key, so the query names the columns it wants with `AS`; the output of one query must not repeat a column name. `USING` keeps one copy of each key, so `SELECT region, product` needs no table name.
- `USING` works for inner and left joins; for a right or full join write the keys in `ON`.
- A NULL key matches nothing in an `ON` equality.
- Rows come back in no promised order unless the query sorts them, so every query that lists rows ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
