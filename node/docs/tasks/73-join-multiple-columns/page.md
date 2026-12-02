# How do I join on multiple columns?

In the SQL text, name every key in `ON`, joined with `AND` (`ON a.x = b.x AND a.y = b.y`), or list the keys spelled alike on both sides in `USING (x, y)`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// West pear has no price, and north apple has no sales.
writeFileSync("sales.csv", "region,product,units\neast,apple,10\neast,pear,5\nwest,apple,7\nwest,pear,3\n");
writeFileSync("prices.csv", "region,product,price\neast,apple,2\neast,pear,4\nwest,apple,3\nnorth,apple,9\n");

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

const s = new Session();

// Put every key in ON, joined with AND. The inner join drops west pear and
// north apple, which have no partner.
await print(await s.sql(
  "SELECT s.region AS region, s.product AS product, s.units AS units, p.price AS price" +
    " FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p" +
    " ON s.region = p.region AND s.product = p.product ORDER BY s.region, s.product",
));

// Keys spelled alike on both sides can go in USING, which keeps one copy of
// each.
await print(await s.sql(
  "SELECT region, product, units, price" +
    " FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p" +
    " USING (region, product) ORDER BY region, product",
));

// A LEFT JOIN on both keys keeps every sale: west pear's price is NULL.
await print(await s.sql(
  "SELECT s.region AS region, s.product AS product, s.units AS units, p.price AS price" +
    " FROM read_csv('sales.csv') AS s LEFT JOIN read_csv('prices.csv') AS p" +
    " ON s.region = p.region AND s.product = p.product ORDER BY s.region, s.product",
));

// On product alone, each sale matches the price of every region that sells
// it: 2 apple sales times 3 apple prices, plus 2 pear sales times 1, is 8.
await print(await s.sql(
  "SELECT count(*) AS n FROM read_csv('sales.csv') AS s JOIN read_csv('prices.csv') AS p" +
    " ON s.product = p.product",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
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

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also joins with the pandas-shaped `merge(on=[...])` and the polars-shaped `join(on=[...])`; the TypeScript package has no frame API, so the example joins in SQL.
- A row joins only when every key matches: west pear has no price and north apple has no sale, so the inner join leaves both out. The left join keeps west pear, with a NULL price.
- Joining on one key of two pairs rows that differ in the other: on `product` alone, each apple sale meets all three apple prices, 8 rows where the right answer has 3.
- `ON` keeps both copies of each key, so the query names the columns it wants with `AS`; the output of one query must not repeat a column name. `USING` keeps one copy of each key, so `SELECT region, product` needs no table name.
- `USING` works for inner and left joins; for a right or full join write the keys in `ON`.
- A NULL key matches nothing in an `ON` equality.
- Rows come back in no promised order unless the query sorts them, so every query that lists rows ends in `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
