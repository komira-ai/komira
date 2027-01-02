import komira
from komira import col, scan_csv, scan_parquet


def main() raises:
    # A Hive-partitioned dataset, one directory per yr and region
    # (sales/yr=2028/region=east/ and so on), written from a CSV file.
    with open("orders.csv", "w") as f:
        f.write(
            "order_id,amount,yr,region\n1,120,2028,east\n2,80,2028,east\n3,45,2028,west\n"
            + "4,200,2029,east\n5,150,2029,east\n6,60,2029,west\n"
        )
    scan_csv("orders.csv").sink_parquet("sales", partition_by=["yr", "region"])

    # scan_parquet of the folder reads every file under it; yr and region
    # become columns. A filter on a partition column keeps only the rows of
    # the matching directories.
    var sales = scan_parquet("sales")
    var recent = sales.filter(col("yr") == 2029)
    print(recent.select("order_id", "yr", "region").sort("order_id").collect())
    print(recent.group_by("region").agg(komira.len().alias("n")).sort("region").collect())

    # A glob that names only the directories wanted reads only their files,
    # and the keys in their path are still columns.
    var east = scan_parquet("sales/yr=2029/region=east/*.parquet")
    print(east.select("order_id", "amount", "yr", "region").sort("order_id").collect())

    # Every file, with no filter.
    print(sales.select("order_id", "region").sort("order_id").collect())
