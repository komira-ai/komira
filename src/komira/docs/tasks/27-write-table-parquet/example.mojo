import komira
from komira import col, scan_csv, scan_parquet


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,amount\n1,Ana,120\n2,Bo,40\n3,Ana,75\n4,Cy,200\n")
    var orders = scan_csv("orders.csv")

    # sink_parquet runs the frame once and writes its rows to one Parquet
    # file, zstd-compressed by default.
    orders.filter(col("amount") >= 75).select("order_id", "customer", "amount").sink_parquet("big_orders.parquet")

    # Read the file back to check it: its row count, and its rows.
    var back = scan_parquet("big_orders.parquet")
    print(back.select(komira.len().alias("rows_written")).collect())
    print(back.sort("order_id").collect())
    print(back.group_by("customer").agg(col("amount").sum().alias("total")).sort("customer").collect())

    # compression picks the codec. The file is written whole or not at all,
    # and an existing one is replaced.
    back.filter(col("customer") == "Ana").sink_parquet("ana.parquet", compression="snappy")
    print(scan_parquet("ana.parquet").sort("order_id").collect())
    orders.filter(col("customer") == "Bo").sink_parquet("ana.parquet")
    print(scan_parquet("ana.parquet").collect())

    # A keyword komira does not write is refused before anything runs.
    try:
        orders.sink_parquet("orders.parquet", compression="brotli")
    except e:
        print(e)
