import komira
from komira import col, scan_csv, scan_parquet
from std.os import listdir
from std.os.path import isdir


def parquet_files(root: String, prefix: String, mut out: List[String]) raises:
    # Every file under `root`, named relative to it.
    for name in listdir(root):
        var path = root + "/" + name
        if isdir(path):
            parquet_files(path, prefix + name + "/", out)
        else:
            out.append(prefix + name)


def main() raises:
    with open("sales.csv", "w") as f:
        f.write("order_id,amount,year,month\n1,120,2027,1\n2,40,2027,2\n3,75,2028,1\n4,200,2027,1\n")

    # sink_parquet with partition_by writes one directory per (year, month)
    # pair, with one file in each; the directory names hold the partition
    # columns, so the files do not.
    scan_csv("sales.csv").sink_parquet("sales_by_month", partition_by=["year", "month"])

    # The files, named relative to the directory.
    var names = List[String]()
    parquet_files("sales_by_month", "", names)
    sort(names)
    for name in names:
        print(name)

    # Read the tree back: the year and month directories become columns again.
    var back = scan_parquet("sales_by_month")
    print(back.select(komira.len().alias("rows_written")).collect())
    print(back.select("order_id", "amount", "year", "month").sort("order_id").collect())

    # A filter on the partition columns keeps the rows of the matching directory.
    var january = back.filter(col("year") == 2027, col("month") == 1)
    print(january.select("order_id").sort("order_id").collect())
