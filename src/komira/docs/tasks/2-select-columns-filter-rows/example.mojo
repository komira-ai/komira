from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,region,amount\n")
        f.write("1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n")
    var orders = scan_csv("orders.csv")

    # The condition in filter, the columns you want in select.
    print(orders.filter(col("amount") > 100).select("order_id", "customer", "amount").sort("order_id").collect())

    # Several conditions: filter keeps the rows where every one is true, and
    # | keeps a row that matches either of two values.
    print(
        orders.filter(col("amount") >= 45, (col("region") == "east") | (col("region") == "north"))
        .select("order_id", "region")
        .sort("order_id")
        .collect()
    )

    # Conditions on two columns joined with &, one column selected.
    print(
        orders.filter((col("region") == "west") & (col("amount") > 100))
        .select("order_id")
        .sort("order_id")
        .collect()
    )
