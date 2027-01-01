from std.os import makedirs
from std.sys import argv

from komira import anonymous, aws_keys, col, files, scan_csv, scan_parquet


def main() raises:
    # Two small Parquet files, written under sales/2026/ of the folder the
    # program runs in.
    makedirs("sales/2026", exist_ok=True)
    with open("orders.csv", "w") as f:
        f.write("region,amount\neast,120\neast,45\nwest,80\nwest,150\n")
    var orders = scan_csv("orders.csv")
    orders.filter(col("region") == "east").sink_parquet("sales/2026/east.parquet")
    orders.filter(col("region") == "west").sink_parquet("sales/2026/west.parquet")

    # The check starts a stand-in for S3 beside the program, which serves the
    # folder sales/ as the bucket `sales`, and gives its address as the first
    # argument. Against real S3, leave out endpoint and url_style.
    var endpoint = String(argv()[1])

    # The credential: its name is yours to choose; its values come from where
    # you keep secrets (these are the stand-in's).
    var keys = aws_keys("sales-reader", key_id="AKIDEXAMPLE", secret="stand-in-secret")
    print(keys)

    # One object, or a glob of objects.
    var east = scan_parquet(
        files("s3://sales/2026/east.parquet", credential=keys.copy(), region="eu-west-1", endpoint=endpoint, url_style="path")
    )
    print(east.sort("amount").collect())
    var sales = scan_parquet(
        files("s3://sales/2026/*.parquet", credential=keys.copy(), region="eu-west-1", endpoint=endpoint, url_style="path")
    )
    print(sales.group_by("region").agg(col("amount").sum().alias("total")).sort("region").collect())
    print(sales.filter(col("amount") > 100).sort("amount").collect())

    # CSV objects in S3 are not read yet: scan_csv refuses the source by name
    # before it asks the store for anything (probe_csv_object.mojo).
    try:
        _ = scan_csv(files("s3://sales/2026/east.csv", credential=keys.copy(), region="eu-west-1", endpoint=endpoint))
    except e:
        print(e.code.value())

    # An https:// location is refused by name when the frame is collected.
    try:
        _ = scan_parquet(files("https://example.com/sales/2026.parquet", credential=anonymous())).collect()
    except e:
        print(e.code.value())
