from komira import col, scan_csv, when


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n4,Ana,200\n5,Bo,\n")
    var orders = scan_csv("orders.csv")

    # when(...).then(...), more .when(...).then(...), then .otherwise(...):
    # the first branch whose condition is true gives the value. A NULL amount
    # makes no comparison true, so the is_null branch is what names it.
    var size = (
        when(col("amount") >= 100).then("large")
        .when(col("amount") >= 50).then("medium")
        .when(col("amount").is_null()).then("unknown")
        .otherwise("small")
    )
    print(orders.with_columns(size.alias("size")).select("order_id", "amount", "size").sort("order_id").collect())

    # Without that branch, order 5 falls through to otherwise.
    var plain = when(col("amount") >= 100).then("large").when(col("amount") >= 50).then("medium").otherwise("small")
    print(orders.with_columns(plain.alias("size")).select("order_id", "amount", "size").sort("order_id").collect())

    # The values can be numbers, or expressions: a 10% discount on large
    # orders, none on the others.
    var discount = when(col("amount") >= 100).then(col("amount") // 10).otherwise(0)
    print(orders.with_columns(discount.alias("discount")).select("order_id", "amount", "discount").sort("order_id").collect())
