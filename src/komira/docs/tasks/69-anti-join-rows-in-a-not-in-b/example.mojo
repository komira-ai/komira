from komira import col, scan_csv


def main() raises:
    # Ana has two orders and Cy one; Bo and Di have none. Order 13 names
    # customer 9, who is not listed, and order 14 has no customer.
    with open("customers.csv", "w") as f:
        f.write("id,name\n1,Ana\n2,Bo\n3,Cy\n4,Di\n")
    with open("orders.csv", "w") as f:
        f.write("order_id,customer_id\n10,1\n11,1\n12,3\n13,9\n14,\n")
    var customers = scan_csv("customers.csv")
    var orders = scan_csv("orders.csv")

    # how="anti" keeps the customers that no order names: each once, with
    # none of the orders' columns.
    var no_orders = customers.join(orders, left_on="id", right_on="customer_id", how="anti")
    print(no_orders.sort("id").collect())

    # A left join, kept where no order matched, finds the same customers.
    var left = customers.join(orders, left_on="id", right_on="customer_id", how="left")
    print(left.filter(col("order_id").is_null()).select("id", "name").sort("id").collect())

    # how="semi" is the other half: the customers that have an order, once
    # each, however many orders they have.
    print(customers.join(orders, left_on="id", right_on="customer_id", how="semi").sort("id").collect())

    # The other way round: the orders whose customer is not listed. Order
    # 14's NULL matches no customer, so it is kept too.
    var orphans = orders.join(customers, left_on="customer_id", right_on="id", how="anti")
    print(orphans.sort("order_id").collect())
