from komira import col, scan_csv


def main() raises:
    # Both files have a city column. Order 13 has customer 4, who is not
    # listed.
    with open("customers.csv", "w") as f:
        f.write("customer_id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Rome\n")
    with open("orders.csv", "w") as f:
        f.write("order_id,customer_id,amount,city\n10,1,120,Oslo\n11,2,80,Bergen\n12,1,45,Oslo\n13,4,200,Rome\n")
    var orders = scan_csv("orders.csv")
    var customers = scan_csv("customers.csv")

    # join(on=...) keeps the rows that match: an inner join.
    var inner = orders.join(customers, on="customer_id")
    print(inner.select("order_id", "name", "amount").sort("order_id").collect())

    # how="left" keeps every order and gives NULL where no customer matches.
    var left = orders.join(customers, on="customer_id", how="left")
    print(left.select("order_id", "name").sort("order_id").collect())

    # The key is kept once. A name both frames have besides the key takes
    # the suffix "_right" on the side of the frame passed to join, unless
    # suffix says otherwise; alias gives each city a name of its own.
    print(", ".join(inner.collect().column_names()))
    var cities = orders.join(customers, on="customer_id", suffix="_customer")
    print(
        cities.select(col("order_id"), col("city").alias("order_city"), col("city_customer").alias("customer_city"))
        .sort("order_id")
        .collect()
    )
