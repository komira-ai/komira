from komira import col, scan_csv


def main() raises:
    # Orders point at customers and products, customers at regions.
    with open("orders.csv", "w") as f:
        f.write("order_id,customer_id,product_id,qty\n1,1,10,2\n2,2,11,1\n3,1,11,3\n4,3,10,1\n")
    with open("customers.csv", "w") as f:
        f.write("customer_id,name,region_id\n1,Ana,100\n2,Bo,200\n3,Cy,100\n")
    with open("products.csv", "w") as f:
        f.write("product_id,product\n10,pen\n11,ink\n")
    with open("regions.csv", "w") as f:
        f.write("region_id,region\n100,north\n200,south\n")

    # One join per extra frame, each on a key the frames before it have: the
    # regions join on region_id, which came in with the customers.
    var joined = (
        scan_csv("orders.csv")
        .join(scan_csv("customers.csv"), on="customer_id")
        .join(scan_csv("products.csv"), on="product_id")
        .join(scan_csv("regions.csv"), on="region_id")
    )
    print(joined.select("order_id", "name", "product", "region", "qty").sort("order_id").collect())

    # The joined rows are a frame like any other: here, the units sold per
    # region and product.
    var units = joined.group_by("region", "product").agg(col("qty").sum().alias("units"))
    print(units.sort("region", "product").collect())
