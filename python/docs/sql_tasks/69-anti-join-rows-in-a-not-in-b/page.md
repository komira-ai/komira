# How do I find rows in A that are not in B (anti-join)?

Keep the rows of A with no match in B: `WHERE NOT EXISTS (SELECT 1 FROM b WHERE b.k = a.k)`, or `a ANTI JOIN b ON b.k = a.k`.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows.
-- Ana has two orders and Cy one; Bo and Di have none. Order 13 names
-- customer 9, who is not listed, and order 14 has no customer: NULLIF(0, 0)
-- is an integer NULL, which COPY writes as an empty field and read_csv reads
-- back as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS name
  UNION ALL SELECT 2, 'Bo'
  UNION ALL SELECT 3, 'Cy'
  UNION ALL SELECT 4, 'Di'
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS order_id, 1 AS customer_id
  UNION ALL SELECT 11, 1
  UNION ALL SELECT 12, 3
  UNION ALL SELECT 13, 9
  UNION ALL SELECT 14, NULLIF(0, 0)
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- NOT EXISTS keeps the customers that have no order.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c
WHERE NOT EXISTS (
  SELECT 1 FROM read_csv('orders.csv') AS o WHERE o.customer_id = c.id
)
ORDER BY id;

-- ANTI JOIN says the same in FROM: each customer with no matching order,
-- once, with none of the orders' columns.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c ANTI JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.id
ORDER BY id;

-- A LEFT JOIN, kept where no order matched.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o
  ON o.customer_id = c.id
WHERE o.order_id IS NULL
ORDER BY id;

-- NOT IN gives no row here: order 14's customer_id is NULL, and
-- x NOT IN (a list that holds a NULL) is never true.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c
WHERE c.id NOT IN (SELECT customer_id FROM read_csv('orders.csv'))
ORDER BY id;

-- Leave the NULLs out of the list, and NOT IN finds Bo and Di.
SELECT c.id AS id, c.name AS name
FROM read_csv('customers.csv') AS c
WHERE c.id NOT IN (
  SELECT customer_id FROM read_csv('orders.csv') WHERE customer_id IS NOT NULL
)
ORDER BY id;

-- The other way round: the orders whose customer is not listed. Order 14's
-- NULL matches no customer, so it is kept too.
SELECT o.order_id AS order_id, o.customer_id AS customer_id
FROM read_csv('orders.csv') AS o
WHERE NOT EXISTS (
  SELECT 1 FROM read_csv('customers.csv') AS c WHERE c.id = o.customer_id
)
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
5
id	name
2	Bo
4	Di
id	name
2	Bo
4	Di
id	name
2	Bo
4	Di
id	name
id	name
2	Bo
4	Di
order_id	customer_id
13	9
14	NULL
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

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 5). The files are read in the query, with `read_csv('<file>')`.
- An anti join returns only A's columns, and a row of A once however many rows of B match it: Ana has two orders and is in no result.
- `NOT EXISTS`, `ANTI JOIN` and `LEFT JOIN ... WHERE o.order_id IS NULL` give the same rows. The left join tests a column of B that is never NULL where a row matched, and the test goes in `WHERE`, after the join.
- `NOT IN (SELECT ...)` is the spelling that surprises: when the list holds a NULL, `x NOT IN` the list is never true, so the fourth query answers no row. Leave the NULLs out of the list, as the fifth query does, or use `NOT EXISTS`, which a NULL in B never empties.
- A NULL key matches nothing, so a row of A whose key is NULL is kept by `NOT EXISTS`: order 14, which has no customer, is among the orders whose customer is not listed.
- An anti join has a direction: the customers with no order (Bo and Di) are not the orders with no customer (13 and 14).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
