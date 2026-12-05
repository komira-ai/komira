# How do I join two tables on a key?

Write `JOIN ... ON` with the key in the condition: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id` pairs each order with its customer, and `LEFT JOIN` keeps the orders that have none.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows.
-- Both files have a city column. Order 13 has customer 4, who is not listed.
COPY (
  SELECT 1 AS customer_id, 'Ana' AS name, 'Oslo' AS city
  UNION ALL SELECT 2, 'Bo', 'Lima'
  UNION ALL SELECT 3, 'Cy', 'Rome'
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS order_id, 1 AS customer_id, 120 AS amount, 'Oslo' AS city
  UNION ALL SELECT 11, 2, 80, 'Bergen'
  UNION ALL SELECT 12, 1, 45, 'Oslo'
  UNION ALL SELECT 13, 4, 200, 'Rome'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- JOIN ... ON keeps the rows that match. read_csv reads each file in the
-- query itself.
SELECT o.order_id AS order_id, c.name AS name, o.amount AS amount
FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c
  ON o.customer_id = c.customer_id
ORDER BY o.order_id;

-- LEFT JOIN keeps every order and gives NULL where no customer matches.
SELECT o.order_id AS order_id, c.name AS name
FROM read_csv('orders.csv') AS o LEFT JOIN read_csv('customers.csv') AS c
  ON o.customer_id = c.customer_id
ORDER BY o.order_id;

-- A name both tables have is told apart by its table alias. Give each an
-- output name of its own.
SELECT o.order_id AS order_id, o.city AS order_city, c.city AS customer_city
FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c
  ON o.customer_id = c.customer_id
ORDER BY o.order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
Count
4
order_id	name	amount
10	Ana	120
11	Bo	80
12	Ana	45
order_id	name
10	Ana
11	Bo
12	Ana
13	NULL
order_id	order_city	customer_city
10	Oslo	Oslo
11	Bergen	Lima
12	Oslo	Oslo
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

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3 and 4). The row order in a CSV file does not matter here, because every query ends in `ORDER BY`.
- The CSV files are read in the query, with `read_csv('<file>')`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- `JOIN` is an inner join: order 13 has customer 4, who is not in `customers.csv`, so it is dropped. `LEFT JOIN` keeps it and gives NULL for the customer's columns, which the output prints as `NULL`.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- A NULL key matches nothing in an `ON` equality.
- Both files have a `city` column. Name each as `o.city` and `c.city` and give each its own output name, as the last query does; the output of one query must not repeat a column name.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
