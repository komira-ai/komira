import komira
from komira import col, scan_csv


def main() raises:
    # Order 6 has no region: the empty field reads as NULL.
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,region\n1,Ana,east\n2,Bo,west\n3,Ana,east\n4,Cy,north\n5,Bo,west\n6,Di,\n")
    var orders = scan_csv("orders.csv")

    # Keep the column, then unique(): one row per distinct value. NULL is a
    # value of its own, as in polars.
    var regions = orders.select("region").unique()
    print(regions.sort("region").collect())

    # How many distinct values: count the rows of unique(). drop_nulls first
    # leaves NULL out.
    print(regions.select(komira.len().alias("regions")).collect())
    print(regions.drop_nulls().select(komira.len().alias("named_regions")).collect())

    # The distinct pairs of two columns.
    print(orders.select("customer", "region").unique().sort("customer").collect())

    # keep="none" keeps only the values no other row has.
    print(orders.select("region").unique(keep="none").sort("region").collect())
    print(orders.unique("region", keep="none").sort("order_id").collect())

    # The values as a Mojo list, read from the sorted answer.
    var named = regions.drop_nulls().sort("region").collect()
    var values = List[String]()
    for row in range(named.num_rows()):
        values.append(named.table().value_str(0, row))
    print(", ".join(values))
