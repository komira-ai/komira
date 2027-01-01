from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("item,qty,spare,price\npen,5,1,2.5\nink,3,0,7.25\npad,4,2,6.0\n")
    var orders = scan_csv("orders.csv")

    # Each computed column is an expression with an alias in select.
    # int + int is an int and float * int is a float. The frame has no / yet,
    # so half the stock is the sum made a float, times 0.5.
    print(
        orders.select(
            col("item"),
            (col("qty") + col("spare")).alias("stock"),
            (col("price") * col("qty")).alias("total"),
            ((col("qty") + col("spare")).cast("float64") * 0.5).alias("half"),
        )
        .sort("item")
        .collect()
    )

    # with_columns adds a column to the frame, and the next verb can read it.
    print(
        orders.with_columns((col("qty") + col("spare")).alias("stock"))
        .with_columns((col("stock") * 2).alias("doubled"))
        .select("item", "stock", "doubled")
        .sort("item")
        .collect()
    )
