import komira
from komira import col, scan_csv


def main() raises:
    # Bo has no order. Order 13 is for customer 9, who is not listed, and
    # order 14 has no customer at all.
    with open("customers.csv", "w") as f:
        f.write("customer_id,name\n1,Ana\n2,Bo\n3,Cy\n")
    with open("orders.csv", "w") as f:
        f.write("order_id,customer_id,amount\n10,1,120\n11,1,45\n12,3,200\n13,9,70\n14,,30\n")
    var customers = scan_csv("customers.csv")
    var orders = scan_csv("orders.csv")

    # how="left" keeps every customer: Bo matches no order, so Bo's order
    # columns are NULL. Orders that match no customer are left out.
    var joined = customers.join(orders, on="customer_id", how="left")
    print(joined.select("name", "order_id", "amount").sort("name", "order_id").collect())

    # Only the unmatched rows: those with a NULL in a column of the right
    # side.
    print(joined.filter(col("order_id").is_null()).select("name").collect())

    # count() counts the values that are not NULL, so a customer with no
    # order counts 0; komira.len() counts Bo's joined row, 1.
    var counts = joined.group_by("name").agg(col("order_id").count().alias("orders"), komira.len().alias("rows"))
    print(counts.sort("name").collect())

    # The customers with no order, from the two frames alone: an anti join
    # keeps the rows of the left frame that match nothing.
    print(customers.join(orders, on="customer_id", how="anti").select("name").collect())

    # how="full" keeps the unmatched rows of both sides; coalesce=True merges
    # the two keys into one. A NULL key matches nothing, so order 14 stays
    # alone.
    var everything = customers.join(orders, on="customer_id", how="full", coalesce=True)
    print(everything.sort("customer_id", "order_id").collect())
