from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,region,amount,note\n1,Ana,east,120,gift\n2,Bo,west,80,rush\n3,Cy,north,200,gift\n")
    var orders = scan_csv("orders.csv")

    # The frame's columns, in the file's order.
    print(", ".join(orders.head(0).collect().column_names()))

    # select keeps the columns you name, in the order you name them.
    print(orders.select("amount", "order_id", "customer").sort("order_id").collect())

    # select takes column expressions too: alias renames a column as it is
    # kept.
    print(orders.select(col("order_id"), col("amount").alias("total")).sort("order_id").collect())

    # To drop region and note, select the columns that stay.
    var dropped = orders.select("order_id", "customer", "amount")
    print(", ".join(dropped.head(0).collect().column_names()))

    # A name the frame does not have fails when the frame runs, naming it.
    try:
        print(orders.select("order_id", "price").collect())
    except e:
        print(e)
