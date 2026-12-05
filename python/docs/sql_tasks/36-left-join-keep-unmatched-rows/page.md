# How do I left join and keep unmatched rows?

Write `LEFT JOIN ... ON`: every row of the left table stays, and the right table's columns are NULL where nothing matched.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows.
-- Bo has no order, and order 13 has customer 9, who is not listed.
COPY (
  SELECT 1 AS customer_id, 'Ana' AS name
  UNION ALL SELECT 2, 'Bo'
  UNION ALL SELECT 3, 'Cy'
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS order_id, 1 AS customer_id, 120 AS amount
  UNION ALL SELECT 11, 1, 45
  UNION ALL SELECT 12, 3, 200
  UNION ALL SELECT 13, 9, 70
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- LEFT JOIN keeps every customer. Bo has no order, so Bo's order columns
-- are NULL. Order 13 matches no customer, so it is left out.
SELECT c.name AS name, o.order_id AS order_id, o.amount AS amount
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.customer_id
ORDER BY c.name, o.order_id;

-- Only the unmatched rows: the customers with no order.
SELECT c.name AS name
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.customer_id
WHERE o.order_id IS NULL
ORDER BY c.name;

-- count(o.order_id) skips NULLs, so a customer with no order counts 0.
-- count(*) counts Bo's one row of NULLs as 1.
SELECT c.name AS name, count(o.order_id) AS n_orders, count(*) AS n_rows
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.customer_id
GROUP BY c.name
ORDER BY c.name;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
Count
4
name	order_id	amount
Ana	10	120
Ana	11	45
Bo	NULL	NULL
Cy	12	200
name
Bo
name	n_orders	n_rows
Ana	2	2
Bo	0	1
Cy	1	1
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

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3 and 4). The files are read in the query, with `read_csv('<file>')`.
- Order 13 belongs to customer 9, who is not in `customers.csv`: a left join drops right rows with no left match. `FULL JOIN` keeps the unmatched rows of both sides; `RIGHT JOIN` keeps every order but drops Bo.
- To find the unmatched rows, add `WHERE o.order_id IS NULL`, a column of the right table that is never NULL where a row matched. The test goes in `WHERE`, after the join; in `ON` it would only change which orders match.
- `count(o.order_id)` skips NULLs, so a customer with no order counts 0; `count(*)` counts the one row the left join gives Bo, so it answers 1.
- A NULL key matches nothing in an `ON` equality.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- Each query gives every column its own output name with `AS`; the output of one query must not repeat a column name.
- Every value the example prints is an integer, a string or NULL, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
