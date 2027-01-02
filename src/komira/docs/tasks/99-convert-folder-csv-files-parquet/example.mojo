import komira
from komira import scan_csv, scan_parquet
from std.os import listdir, makedirs


def main() raises:
    # A folder of CSV files with the same columns.
    makedirs("sales")
    with open("sales/jan.csv", "w") as f:
        f.write("order_id,item,qty\n1,apple,3\n2,pear,5\n")
    with open("sales/feb.csv", "w") as f:
        f.write("order_id,item,qty\n3,apple,2\n4,fig,7\n5,pear,1\n")
    with open("sales/mar.csv", "w") as f:
        f.write("order_id,item,qty\n6,fig,4\n")

    # One Parquet file per CSV file: scan_csv reads the rows and sink_parquet
    # writes them. The folder written into must exist. Reading the new file
    # back counts the rows it holds.
    makedirs("parquet")
    var names = listdir("sales")
    sort(names)
    for name in names:
        if not name.endswith(".csv"):
            continue
        var stem = String(name[byte = : name.byte_length() - 4])
        var dest = "parquet/" + stem + ".parquet"
        scan_csv("sales/" + name).sink_parquet(dest)
        var counted = scan_parquet(dest).select(komira.len().alias("n")).collect()
        print(name, "->", stem + ".parquet", Int(counted.table().value_i64(0, 0)), "rows")

    # Read one of the new files back.
    print(scan_parquet("parquet/feb.parquet").sort("order_id").collect())

    # The folder of new files reads as one table.
    print(scan_parquet("parquet").select(komira.len().alias("n"), komira.col("qty").sum().alias("qty")).collect())
