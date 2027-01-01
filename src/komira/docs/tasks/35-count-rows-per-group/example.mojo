import komira
from komira import col, scan_csv


def main() raises:
    # Order 6 has no amount, and order 7 no region: the empty fields read as
    # NULL.
    with open("orders.csv", "w") as f:
        f.write(
            "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n"
            + "5,Bo,west,150\n6,Di,west,\n7,Ed,,60\n"
        )
    var orders = scan_csv("orders.csv")

    # group_by the key and count each group's rows with komira.len(). The
    # rows with no region are a group of their own, the NULL key.
    var per_region = orders.group_by("region").agg(komira.len().alias("orders"))
    print(per_region.sort("region").collect())

    # komira.len() counts rows; col(...).count() counts the values that are
    # not NULL, so west has 3 rows and 2 amounts.
    var both = orders.group_by("region").agg(komira.len().alias("rows"), col("amount").count().alias("amounts"))
    print(both.sort("region").collect())

    # The busiest first, ties by region with the NULL region last: the count
    # is ranked from the top into a column to sort by, which select drops.
    var ranked = per_region.with_columns(col("orders").rank("dense", descending=True).alias("place"))
    var busiest = ranked.sort("place", "region", nulls_last=True).select("region", "orders")
    print(busiest.collect())
    print(busiest.head(2).collect())

    # Two keys: one row per pair that occurs.
    var pairs = orders.group_by("region", "customer").agg(komira.len().alias("orders"))
    print(pairs.sort("region", "customer").collect())
