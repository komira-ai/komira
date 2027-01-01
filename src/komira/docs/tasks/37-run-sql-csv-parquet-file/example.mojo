import komira
from komira import col, scan_csv, scan_parquet


def main() raises:
    # A CSV file and a Parquet file to query. The Parquet file is written
    # here from a CSV file with sink_parquet.
    with open("sales.csv", "w") as f:
        f.write("id,region,amount\n1,east,120\n2,west,80\n3,east,45\n4,north,200\n5,west,150\n")
    with open("targets.csv", "w") as f:
        f.write("region,target\neast,100\nwest,100\nnorth,150\n")
    scan_csv("targets.csv").sink_parquet("targets.parquet")

    # Each file is a frame, and the query is the frame's verbs. GROUP BY with
    # three aggregates, each named, ordered by the key:
    var sales = scan_csv("sales.csv")
    var by_region = sales.group_by("region").agg(
        komira.len().alias("orders"), col("amount").max().alias("biggest"), col("amount").mean().alias("mean")
    )
    print(by_region.sort("region").collect())
    var goals = scan_parquet("targets.parquet")
    print(goals.sort("region").collect())

    # A join of the two files, then a WHERE over columns of both.
    var both = sales.join(goals, on="region")
    print(both.filter(col("amount") > col("target")).select("id", "region", "amount", "target").sort("id").collect())

    # A frame is a query you keep building on, as a view: filter it, then
    # select from it.
    var big = sales.filter(col("amount") > 100)
    print(big.select("id", "amount").sort("id").collect())
    print(goals.filter(col("target") > 100).select("region").collect())
