# How do I count rows per group?

Write `count(*)` with `GROUP BY` the key: one row per group, with the number of its rows.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Order 6 has no
-- amount: NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
  UNION ALL SELECT 6, 'Di', 'east', NULLIF(0, 0)
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- count(*) counts the rows of each GROUP BY key. Sort by the count, and
-- break its ties by the key.
SELECT region, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY orders DESC, region;

-- The two biggest groups: LIMIT after the sort.
SELECT region, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY orders DESC, region
LIMIT 2;

-- Two keys: one row per pair that occurs.
SELECT region, customer, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region, customer
ORDER BY region, customer;

-- count(amount) counts the values that are not NULL; count(*) counts rows.
SELECT region, count(*) AS orders, count(amount) AS with_amount
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;

-- HAVING keeps the groups whose count passes a test.
SELECT region, count(*) AS orders
FROM read_csv('orders.csv')
GROUP BY region
HAVING count(*) > 1
ORDER BY region;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
region	orders
east	3
west	2
north	1
region	orders
east	3
west	2
region	customer	orders
east	Ana	2
east	Di	1
north	Cy	1
west	Bo	2
region	orders	with_amount
east	3	2
north	1	1
west	2	2
region	orders
east	3
west	2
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (6). Order 6's amount is `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL.
- `count(*)` counts rows; `count(amount)` counts the values of `amount` that are not NULL, so order 6, which has no amount, counts in the first and not in the second.
- `GROUP BY` takes several keys, `GROUP BY region, customer`, and gives one row per pair that occurs in the data; a pair that never occurs has no row.
- `HAVING` filters the groups after they are counted, where `WHERE` filters the rows before.
- A grouped query gives its rows in no promised order. Sort them with `ORDER BY`, by the count to rank the groups, and add the key to break ties, as `ORDER BY orders DESC, region` does; `LIMIT` after it keeps the biggest groups.
- `count` answers an integer, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
