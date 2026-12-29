"""A small analysis job: read a Parquet file and a CSV file, join them, group,
rank inside each group with window functions, keep the top customers and write
the result to Parquet.

    python analysis_job.py <directory>

The program writes its two inputs into <directory> (`orders.parquet` and
`customers.csv`), runs the job with komira, writes the answer to
`top_customers.parquet` there, and prints it. The amounts are whole cents
(int64), so every sum is exact and DuckDB, given the same job as SQL, gives the
same rows.
`python/tests/test_analysis_job.py` runs this file from the installed wheel and
compares every answer with DuckDB's, run live.
"""

import csv
import os
import sys

import komira
import pyarrow as pa
import pyarrow.parquet as pq

REGIONS = ("east", "north", "west")

CUSTOMERS = 12

ORDERS = 240


def write_inputs(directory):
    """Writes `orders.parquet` and `customers.csv` into `directory`; returns
    their paths.

    The orders name customers 1 to 14 and the CSV file lists 1 to 12, so the
    inner join drops the orders of customers 13 and 14; one order in five has
    quantity 0 and the job's filter drops it.
    """
    orders = os.path.join(directory, "orders.parquet")
    customers = os.path.join(directory, "customers.csv")
    pq.write_table(
        pa.table(
            {
                "order_id": pa.array(range(1, ORDERS + 1), pa.int64()),
                "customer_id": pa.array([1 + (i * 5 + i // 3) % 14 for i in range(ORDERS)], pa.int64()),
                "amount_cents": pa.array([25 * (1 + (i * 37) % 400) for i in range(ORDERS)], pa.int64()),
                "quantity": pa.array([i % 5 for i in range(ORDERS)], pa.int64()),
            }
        ),
        orders,
    )
    with open(customers, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["id", "name", "region"])
        for i in range(1, CUSTOMERS + 1):
            w.writerow([i, "customer_{:02d}".format(i), REGIONS[i % len(REGIONS)]])
    return orders, customers


def spend_by_customer(orders, customers, order_key="customer_id"):
    """What each customer spent: the orders joined to the customers on
    `order_key` (the customer's id), orders with quantity 0 dropped, counted
    and summed per customer. The sums are cast to BIGINT, whatever width the
    engine gives a sum."""
    joined = orders[orders["quantity"] > 0].merge(customers, left_on=order_key, right_on="id")
    spend = joined.groupby(["region", "name"]).agg(n_orders=("order_id", "size"), total_cents=("amount_cents", "sum"))
    return spend.rename(columns={"name": "customer"}).astype({"total_cents": "int64"})


def top_per_region(orders, customers, order_key="customer_id"):
    """The top two customers of each region: each customer's place among its
    region's customers by total (the larger first, ties by name), and the
    region's running total down that order."""
    ranked = spend_by_customer(orders, customers, order_key).sort_values(
        ["region", "total_cents", "customer"], ascending=[True, False, True]
    )
    by_region = ranked.groupby("region")["total_cents"]
    ranked = ranked.assign(
        place=by_region.rank(method="first", ascending=False).astype("int64"),
        running_total=by_region.cumsum(),
    ).astype({"running_total": "int64"})
    top = ranked[ranked["place"] <= 2].sort_values(["region", "place"])
    return top[["region", "customer", "n_orders", "total_cents", "place", "running_total"]]


def top_overall(orders, customers):
    """The three customers that spent the most, over all regions."""
    spend = spend_by_customer(orders, customers).sort_values(["total_cents", "customer"], ascending=[False, True])
    return spend.head(3)[["customer", "region", "total_cents"]]


def run(directory):
    """Runs the job with komira over the inputs in `directory`; returns
    {"per_region": rows, "overall": rows, "written": rows}, each a list of
    dicts. `written` is read back from the Parquet file the job wrote."""
    orders, customers = write_inputs(directory)
    output = os.path.join(directory, "top_customers.parquet")
    with komira.Session() as s:
        o = komira.read_parquet(orders, session=s)
        c = komira.read_csv(customers, session=s)
        per_region = top_per_region(o, c)
        rows = per_region.materialize().to_arrow().to_pylist()
        overall = top_overall(o, c).materialize().to_arrow().to_pylist()
        per_region.to_parquet(output)
    return {"per_region": rows, "overall": overall, "written": pq.read_table(output).to_pylist()}


def main(argv):
    if len(argv) != 2:
        raise SystemExit("usage: analysis_job.py <directory>")
    answer = run(argv[1])
    print("top two customers of each region:")
    for row in answer["per_region"]:
        print(row)
    print("top three customers overall:")
    for row in answer["overall"]:
        print(row)


if __name__ == "__main__":
    main(sys.argv)
