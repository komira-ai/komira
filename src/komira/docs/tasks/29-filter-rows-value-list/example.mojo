from komira import Expr, col, scan_csv


def is_in(column: String, values: List[String]) -> Expr:
    """True where the column equals one of `values`: one == per value,
    joined with |."""
    var found = col(column) == values[0]
    for i in range(1, len(values)):
        found = found | (col(column) == values[i])
    return found^


def main() raises:
    with open("orders.csv", "w") as f:
        f.write(
            "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Cy,south,60\n"
        )
    var orders = scan_csv("orders.csv")

    # A short list, written out: the rows whose region is east or north.
    var east_or_north = (col("region") == "east") | (col("region") == "north")
    print(orders.filter(east_or_north).select("order_id", "region").sort("order_id").collect())

    # ~ negates it: the other rows.
    print(orders.filter(~east_or_north).select("order_id", "region").sort("order_id").collect())

    # A list the program holds: the predicate is built from it.
    var wanted: List[String] = ["east", "north"]
    print(orders.filter(is_in("region", wanted)).sort("order_id").collect())

    # Numbers work the same way.
    var ids = (col("order_id") == 2) | (col("order_id") == 4) | (col("order_id") == 6)
    print(orders.filter(ids).select("order_id", "customer").sort("order_id").collect())
