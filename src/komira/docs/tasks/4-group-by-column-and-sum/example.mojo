import komira
from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,region,amount\n1,east,120.5\n2,west,80.0\n3,east,45.25\n4,north,200.0\n5,west,150.5\n")
    var orders = scan_csv("orders.csv")

    # group_by the column, sum() the other, sort to fix the row order.
    # The sum of a float column is a float.
    print(orders.group_by("region").agg(col("amount").sum().alias("total")).sort("region").collect())

    # Several aggregates in one pass, each named. komira.len() counts the
    # rows of each group.
    print(
        orders.group_by("region")
        .agg(komira.len().alias("orders"), col("amount").sum().alias("total"), col("amount").max().alias("largest"))
        .sort("region")
        .collect()
    )
