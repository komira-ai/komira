from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,200\n")
    var orders = scan_csv("orders.csv")

    # The columns in the file's order.
    print(", ".join(orders.head(0).collect().column_names()))

    # select names every column in the order you want.
    var reordered = orders.select("amount", "customer", "order_id")
    print(", ".join(reordered.head(0).collect().column_names()))
    print(reordered.sort("order_id").collect())

    # One column to the front, the others in their order: name them all.
    var front = orders.select("amount", "order_id", "customer")
    print(front.sort("order_id").head(1).collect())

    # The columns in name order: sort the list of names, then select them.
    var names = orders.head(0).collect().column_names()
    sort(names)
    print(", ".join(names))
    print(orders.select(names[0], names[1], names[2]).sort("order_id").head(1).collect())

    # Expressions reorder as they compute: a column made by with_columns
    # goes last, and select moves it.
    var doubled = orders.with_columns((col("amount") * 2).alias("double"))
    print(", ".join(doubled.head(0).collect().column_names()))
    print(doubled.select("order_id", "double", "amount", "customer").sort("order_id").head(1).collect())
