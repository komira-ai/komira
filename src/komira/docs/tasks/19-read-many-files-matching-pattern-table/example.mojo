import komira
from komira import LazyFrame, col, concat, scan_csv, scan_parquet
from std.os import listdir, makedirs


def main() raises:
    # One file per month in a folder, all with the same columns, as CSV and
    # as Parquet, and a Parquet file that does not match the pattern beside
    # them. The same files also go in a folder per month named month=<month>,
    # the layout Hive and Spark write.
    makedirs("sales")
    var months: List[String] = ["jan", "feb", "mar"]
    var rows: List[String] = ["1,a,2.5\n2,b,3.5\n", "3,c,1.5\n", "4,d,0.5\n5,e,4.5\n"]
    for i in range(len(months)):
        var csv = String("sales/sales_") + months[i] + ".csv"
        with open(csv, "w") as f:
            f.write(String("id,name,amt\n") + rows[i])
        scan_csv(csv).sink_parquet(String("sales/sales_") + months[i] + ".parquet")
        makedirs(String("by_month/month=") + months[i])
        scan_csv(csv).sink_parquet(String("by_month/month=") + months[i] + "/data.parquet")
    with open("notes.csv", "w") as f:
        f.write("id,name,amt\n9,skip,9.0\n")
    scan_csv("notes.csv").sink_parquet("sales/notes.parquet")

    # Parquet: the pattern in the path reads every file it matches as one
    # frame, and the frame aggregates like any other.
    var sales = scan_parquet("sales/sales_*.parquet")
    print(sales.sort("id").collect())
    print(sales.select(komira.len().alias("n"), col("amt").sum().alias("total")).collect())

    # A pattern can also list the names it matches, in braces.
    print(scan_parquet("sales/sales_{jan,feb,mar}.parquet").sort("id").collect())

    # A folder of key=value folders reads as one frame, the key a column.
    print(scan_parquet("by_month").sort("id").collect())

    # CSV: scan_csv reads one file, so the program lists the folder, scans
    # each file that matches and stacks the frames with concat.
    var frames = List[LazyFrame]()
    for name in listdir("sales"):
        if name.startswith("sales_") and name.endswith(".csv"):
            frames.append(scan_csv(String("sales/") + name))
    print(len(frames), "csv files")
    print(concat(frames).sort("id").collect())
