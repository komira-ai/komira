import komira
from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write(
            "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Cy,north,60\n"
        )
    var orders = scan_csv("orders.csv")

    # group_by(...).agg(...) takes any number of aggregates; alias names each
    # output. One row per region, the key first.
    print(
        orders.group_by("region")
        .agg(
            komira.len().alias("orders"),
            col("amount").sum().alias("revenue"),
            col("amount").max().alias("largest"),
            col("amount").mean().alias("average"),
        )
        .sort("region")
        .collect()
    )

    # Without group_by, a select of aggregates reduces the frame to one row.
    print(
        orders.select(
            komira.len().alias("orders"),
            col("amount").sum().alias("revenue"),
            col("amount").min().alias("smallest"),
            col("amount").max().alias("largest"),
        ).collect()
    )

    # An aggregate keeps its input's name, so two aggregates of one column
    # need an alias each: without one they are refused.
    try:
        _ = orders.select(col("amount").min(), col("amount").max()).collect()
    except e:
        print(e)
