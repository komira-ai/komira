from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n")
    var orders = scan_csv("orders.csv")

    # alias gives a column its new name; select keeps the columns it lists.
    var renamed = orders.select(col("order_id").alias("id"), col("customer").alias("name"), col("amount").alias("total"))
    print(renamed.sort("id").collect())

    # Rename one column and keep the others: list them all, the renamed one
    # with alias.
    print(orders.select(col("order_id"), col("customer"), col("amount").alias("total")).sort("order_id").collect())

    # alias also names a computed column, and with_columns keeps every other
    # column as it is.
    print(orders.with_columns((col("amount") * 2).alias("double_amount")).sort("order_id").collect())

    # Two columns given the same name are refused when the frame is collected.
    var code = String("")
    try:
        _ = orders.select(col("order_id").alias("id"), col("amount").alias("id")).collect()
    except e:
        code = e.code.value()
    print(code)
